import AppKit
import SwiftUI

extension Notification.Name {
    static let openJournalDay = Notification.Name("SuishouOpenJournalDay")
}

struct JournalEditor: NSViewRepresentable {
    var text: Binding<String>
    var font: NSFont
    var placeholder: String
    var editable: Bool = true
    var focusOnInsert: (() -> Void)?
    var selectionChanged: (String) -> Void
    var makeTask: (String) -> Void

    final class Field: NSTextView {
        var placeholder = ""
        var makeTask: ((String) -> Void)?
        var focusOnInsert: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            handleInsertion()
        }

        func handleInsertion() {
            guard window != nil, focusOnInsert != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let complete = self.focusOnInsert, let window = self.window,
                      self.isEditable, window.makeFirstResponder(self) else { return }
                self.focusOnInsert = nil
                complete()
            }
        }

        var selectedText: String {
            (string as NSString).substring(with: selectedRange()).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if string.isEmpty, !hasMarkedText() {
                (placeholder as NSString).draw(at: .zero, withAttributes: [
                    .font: font ?? NSFont.systemFont(ofSize: 14),
                    .foregroundColor: NSColor.placeholderTextColor
                ])
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let selection = selectedText
            let menu = super.menu(for: event) ?? NSMenu()
            if !selection.isEmpty {
                let action = NSMenuItem(title: "转为任务", action: #selector(convertSelection(_:)), keyEquivalent: "")
                action.target = self
                action.representedObject = selection
                menu.insertItem(.separator(), at: 0)
                menu.insertItem(action, at: 0)
            }
            return menu
        }

        @objc private func convertSelection(_ item: NSMenuItem) {
            if let text = item.representedObject as? String { makeTask?(text) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: JournalEditor
        init(_ parent: JournalEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let field = notification.object as? Field else { return }
            field.needsDisplay = true
            if !field.hasMarkedText() { parent.text.wrappedValue = field.string }
        }

        func textDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? Field, field.isEditable,
                  parent.text.wrappedValue != field.string else { return }
            parent.text.wrappedValue = field.string
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let field = notification.object as? Field else { return }
            let selected = field.selectedText
            DispatchQueue.main.async { [weak self] in self?.parent.selectionChanged(selected) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.drawsBackground = false
        field.textContainerInset = .zero
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.widthTracksTextView = true
        field.isHorizontallyResizable = false
        field.isVerticallyResizable = false
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        field.defaultParagraphStyle = style
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.isEditable = editable
        field.isSelectable = true
        field.placeholder = placeholder
        field.makeTask = makeTask
        field.setAccessibilityLabel(placeholder)
        if field.font != font { field.font = font }
        if field.string != text.wrappedValue, !field.hasMarkedText() { field.string = text.wrappedValue }
        field.focusOnInsert = focusOnInsert
        field.handleInsertion()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Field, context: Context) -> CGSize? {
        guard let width = proposal.width, let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.containerSize = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        return CGSize(width: width, height: ceil(max(font.pointSize + 5, height)) + 2)
    }
}

struct JournalItemRow: View {
    let item: JournalItem
    let sourceSentence: String?
    let activeSource: JournalSource?
    let isFirst: Bool
    let isLast: Bool
    let compact: Bool
    @Binding var focusRequest: UUID?
    let save: (String) -> Void
    let remove: () -> Void
    let makeTask: (String) -> Void
    @State private var selectedText = ""
    @State private var hovered = false
    @FocusState private var menuFocused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var markerX: CGFloat { compact ? 4 : 52 }
    private let markerY: CGFloat = 24
    private var sentence: String { sourceSentence ?? item.sentence }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if !compact {
                time.frame(width: 38, alignment: .trailing).padding(.trailing, 10)
            }
            Circle()
                .fill(isFirst || hovered ? SuishouTheme.accent : SuishouTheme.paper)
                .overlay {
                    Circle().strokeBorder(isFirst || hovered ? .clear : SuishouTheme.muted.opacity(0.55))
                }
                .frame(width: 8, height: 8)
                .frame(height: 20)
                .padding(.trailing, 10)
                .accessibilityHidden(true)
            if compact {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if item.timeLabel != nil { time }
                        sourceIcons
                        Spacer(minLength: 0)
                        actions
                    }
                    editor
                }
            } else {
                sourceIcons.padding(.trailing, 10)
                editor
                actions.padding(.leading, 6)
            }
        }
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .background(alignment: .topLeading) {
            if !isFirst || !isLast {
                Rectangle()
                    .fill(SuishouTheme.line)
                    .frame(width: 1, height: isLast ? markerY : nil)
                    .padding(.top, isFirst ? markerY : 0)
                    .padding(.leading, markerX - 0.5)
                    .accessibilityHidden(true)
            }
        }
    }

    private var editor: some View {
        JournalEditor(
            text: Binding(get: { sentence }, set: save),
            font: .systemFont(ofSize: 15),
            placeholder: "写一句日记",
            editable: sourceSentence == nil,
            focusOnInsert: focusRequest == item.id ? { focusRequest = nil } : nil,
            selectionChanged: { selectedText = $0 },
            makeTask: makeTask
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var time: some View {
        Text(item.timeLabel ?? "")
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(SuishouTheme.workspaceSecondaryText)
            .frame(height: 20)
            .accessibilityLabel(item.timeLabel.map { "发生时间 \($0)" } ?? "未记录时间")
    }

    private var actions: some View {
        let visible = hovered || menuFocused || voiceOver || !selectedText.isEmpty
        return Menu {
            Button("转为任务") {
                makeTask(selectedText.isEmpty ? sentence.trimmingCharacters(in: .whitespacesAndNewlines) : selectedText)
            }
            .disabled(sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("删除", role: .destructive, action: remove)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.vertical, -3)
        .focused($menuFocused)
        // The borderless AppKit menu draws its own label. Fade the whole
        // control, retaining its layout and focus target between rows.
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 6))
        .opacity(visible ? 1 : 0.001)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: visible)
        .help("转为任务或删除")
        .accessibilityLabel("记录操作")
        .accessibilityIdentifier("journalItemActions")
    }

    private var sourceIcons: some View {
        let entries = item.evidence.filter { activeSource == nil || $0.source == activeSource }
        let sources = Set(entries.map(\.source)).sorted { $0.rawValue < $1.rawValue }
        return VStack(spacing: 3) {
            ForEach(sources, id: \.self) { source in
                let descriptions = entries.filter { $0.source == source }.flatMap { row in
                    [row.context].compactMap { $0 } + row.links.map(\.title)
                }
                JournalSourceIcon(source: source, details: NSOrderedSet(array: descriptions).array as? [String] ?? descriptions)
            }
        }
        .frame(width: 17)
        .padding(.top, 2)
    }
}

@MainActor
private struct JournalSourceIcon: View {
    let source: JournalSource
    let details: [String]

    private static let wechat = appIcon("com.tencent.xinWeChat")
    private static let feishu = appIcon("com.electron.lark") ?? appIcon("com.bytedance.ee.lark")

    private static func appIcon(_ bundleID: String) -> NSImage? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: app.path)
    }

    var body: some View {
        let title = ([source.rawValue] + details.filter { !$0.isEmpty }).joined(separator: " · ")
        let icon = source == .wechat ? Self.wechat : source == .feishu ? Self.feishu : nil
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: source == .wechat ? "bubble.left.and.bubble.right.fill" :
                    source == .feishu ? "paperplane.fill" : "link")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(source == .wechat ? Color.green : SuishouTheme.workspaceUpcoming)
            }
        }
        .frame(width: 15, height: 15)
        .help(title)
        .accessibilityLabel(title)
    }
}

struct JournalTaskSheet: View {
    let draft: JournalTaskDraft
    let topics: [InboxClassificationItem]
    let commit: (String, String?, Date?) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var topic: String?
    @State private var hasDate = false
    @State private var date = Date()
    @State private var failed = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新建任务").font(.headline)
            TextField("标题", text: $title)
                .focused($titleFocused)
                .accessibilityIdentifier("journalTaskTitle")
            HStack {
                Picker("分类", selection: $topic) {
                    Text("无分类").tag(nil as String?)
                    ForEach(topics) { item in Text(item.name).tag(Optional(item.id)) }
                }
                Toggle("设置日期", isOn: $hasDate)
            }
            if hasDate { DatePicker("日期", selection: $date, displayedComponents: .date) }
            VStack(alignment: .leading, spacing: 4) {
                Text("来自 \(draft.day) 的日记").font(.caption)
                Text(draft.quotation).lineLimit(4)
            }
            .foregroundStyle(SuishouTheme.workspaceSecondaryText)
            if failed { Text("任务未保存，请重试。").foregroundStyle(SuishouTheme.overdue) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("创建任务") {
                    if commit(title.trimmingCharacters(in: .whitespacesAndNewlines), topic, hasDate ? date : nil) {
                        dismiss()
                    } else {
                        failed = true
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 390)
        .onAppear {
            title = String((draft.quotation.split(whereSeparator: \.isNewline).first ?? "").prefix(100))
            titleFocused = true
        }
    }
}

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
    var selectionChanged: (String) -> Void
    var makeTask: ((String) -> Void)?

    final class Field: NSTextView {
        var placeholder = ""
        var makeTask: ((String) -> Void)?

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
            if makeTask != nil, !selection.isEmpty {
                let action = NSMenuItem(title: "转为任务", action: #selector(convertSelection(_:)), keyEquivalent: "")
                action.target = self
                action.image = NevenModule.task.menuImage()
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
    var embedded = false
    let entry: JournalVisibleEntry
    let openOriginal: (() -> Void)?
    var visibility: CaptureBrowseCatalog.DiaryDisplay.Mode? = nil
    var setVisibility: ((CaptureBrowseCatalog.DiaryDisplay.Mode) -> Void)? = nil
    let suggestionHandled: Bool
    let isFirst: Bool
    let isLast: Bool
    let compact: Bool
    let revealEvidence: Bool
    let save: (String) -> Void
    let remove: () -> Void
    let makeTask: ((String) -> Void)?
    @State private var selectedText = ""
    @State private var hovered = false
    @FocusState private var menuFocused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var markerX: CGFloat { compact ? 10 : 58 }
    private let markerY: CGFloat = 24
    private var sentence: String {
        embedded && DiaryStory.calendarOnly(entry.sources) ? DiaryStory.calendarTitle(entry.sentence) : entry.sentence
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if !embedded {
                if !compact {
                    time.frame(width: 38, alignment: .trailing).padding(.trailing, 10)
                }
                DiaryMarker(symbol: DiaryMarker.symbol(for: entry.sources))
                    .padding(.trailing, 10)
            }
            if compact && !embedded {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if entry.timeLabel != nil { time }
                        if needsSourceIcons { sourceIcons }
                        Spacer(minLength: 0)
                        actions
                    }
                    editor
                }
            } else {
                if needsSourceIcons { sourceIcons.padding(.trailing, 10) }
                editor
                actions.padding(.leading, 6)
            }
        }
        .padding(.vertical, embedded ? 4 : 14)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .background(alignment: .topLeading) {
            if !embedded {
                DiaryRail(first: isFirst, last: isLast, center: markerY)
                    .padding(.leading, markerX - 0.5)
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 4) {
            JournalEditor(
                text: Binding(get: { sentence }, set: save),
                font: .systemFont(ofSize: 15),
                placeholder: "写一句日记",
                editable: !entry.isExcerpt,
                selectionChanged: { selectedText = $0 },
                makeTask: makeTask
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(entry.sources.map(DiaryBrowser.sourceLabel).joined(separator: " · "))
            if let openOriginal {
                Button(action: openOriginal) { NevenActionIcon.external.label("查看原记录", size: 13) }
                    .buttonStyle(.link).font(.caption)
            }
            if let makeTask, entry.item.suggestedTask == true {
                if suggestionHandled {
                    NevenActionIcon.check.label("已处理", size: 13).font(.caption).foregroundStyle(.secondary)
                } else {
                    Button { makeTask(sentence) } label: {
                        NevenModule.task.label("建议设为任务", size: 15).font(.callout)
                    }
                    .buttonStyle(.plain).foregroundStyle(SuishouTheme.accent)
                    .help("来自全天记录，核对说话人和日期后再创建")
                }
            }
            if entry.item.evidence.count > 1 {
                JournalEvidenceDisclosure(entries: entry.evidence, reveal: revealEvidence)
            }
        }
    }

    private var time: some View {
        Text(entry.timeLabel ?? "")
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(RecordTimeColor.metadata)
            .frame(height: 20)
            .accessibilityLabel(entry.timeLabel.map { "发生时间 \($0)" } ?? "未记录时间")
    }

    private var actions: some View {
        let visible = hovered || menuFocused || voiceOver || !selectedText.isEmpty
        return Menu {
            if let makeTask {
                Button {
                    makeTask(selectedText.isEmpty ? sentence.trimmingCharacters(in: .whitespacesAndNewlines) : selectedText)
                } label: { NevenModule.task.label("转为任务", size: 16) }
                .disabled(suggestionHandled || sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let setVisibility, DiaryStory.canChooseDisplay(entry.sources) {
                DiaryDisplayMenu(current: visibility, apply: setVisibility)
            }
            NevenActionIcon.trash.button("删除", role: .destructive, action: remove)
        } label: {
            NevenActionIcon.more.image()
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .workspaceIconMenu()
        .padding(.vertical, -3)
        .focused($menuFocused)
        // The borderless AppKit menu draws its own label. Fade the whole
        // control, retaining its layout and focus target between rows.
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 6))
        .opacity(visible ? 1 : 0.001)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: visible)
        .help(makeTask == nil ? "删除" : "转为任务或删除")
        .accessibilityLabel("记录操作")
        .accessibilityIdentifier("journalItemActions")
    }

    private var needsSourceIcons: Bool {
        entry.icons.count > 1 || (!embedded && DiaryLens.includesChat(entry.sources))
    }

    private var sourceIcons: some View {
        VStack(spacing: 3) {
            ForEach(entry.icons, id: \.self) { source in
                JournalSourceIcon(source: source, evidence: entry.evidence)
            }
        }
        .frame(width: 17)
        .padding(.top, 2)
    }
}

private struct JournalDisclosureButton: View {
    let title: String
    let label: String
    @Binding var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 6) {
                NevenActionIcon.forward.image(14)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: expanded)
                Text(title).monospacedDigit()
            }
            .frame(minHeight: 22).padding(.trailing, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
        .accessibilityLabel(label)
        .accessibilityValue(expanded ? "已展开" : "已收起")
    }
}

struct JournalEvidenceDisclosure: View {
    let entries: [JournalEvidence]
    let reveal: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            JournalDisclosureButton(title: "\(entries.count) 条", label: "\(entries.count) 条来源记录",
                                    expanded: $expanded)
                .accessibilityIdentifier("journalEvidence")
            if expanded {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(entries.indices, id: \.self) { index in
                        let entry = entries[index]
                        HStack(alignment: .top, spacing: 6) {
                            JournalSourceIcon(source: entry.source, evidence: [entry])
                            if let time = entry.displayTime {
                                Text(time).monospacedDigit().fixedSize().foregroundStyle(RecordTimeColor.metadata)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.sentence).lineSpacing(2).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                JournalSourceLinks(links: entry.links)
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
        .onChange(of: reveal, initial: true) { _, value in expanded = value }
    }
}

private struct JournalSourceLinks: View {
    let links: [JournalEvidence.Link]

    var body: some View {
        let valid = links.filter { JournalInput.validFeishuURL($0.url) }
        if valid.count > 1 {
            Menu {
                ForEach(valid.indices, id: \.self) { index in
                    Link(valid[index].title, destination: valid[index].url)
                }
            } label: {
                Text("查看原文 · \(valid.count)")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        } else if let link = valid.first {
            Link("查看原文", destination: link.url).help(link.title)
        }
    }
}

struct JournalOtherRecords: View {
    let entries: [JournalVisibleEntry]
    let searchTerms: [String]
    let remove: (JournalItem) -> Void
    let promote: (UUID) -> Void
    @State private var expanded = false

    var body: some View {
        let title = "其他记录 · \(entries.count)"
        VStack(alignment: .leading, spacing: 0) {
            JournalDisclosureButton(title: title, label: title, expanded: $expanded)
                .font(.callout).accessibilityIdentifier("journalOtherRecords")
            if expanded {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                if let time = entry.timeLabel { Text(time).monospacedDigit() }
                                ForEach(entry.icons, id: \.self) { source in
                                    JournalSourceIcon(source: source, evidence: entry.evidence)
                                }
                                Text(entry.item.section.rawValue)
                                Spacer(minLength: 4)
                                Button("移入正文") { promote(entry.id) }
                                    .buttonStyle(.link)
                                    .accessibilityIdentifier("journalPromoteOther")
                                Button("删除", role: .destructive) { remove(entry.item) }.buttonStyle(.link)
                            }
                            .font(.system(size: 12)).foregroundStyle(RecordTimeColor.metadata)
                            Text(entry.sentence).font(.system(size: 14)).lineSpacing(2)
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            if entry.item.evidence.count > 1 {
                                JournalEvidenceDisclosure(entries: entry.evidence, reveal: !searchTerms.isEmpty)
                            } else if let source = entry.evidence.first {
                                JournalSourceLinks(links: source.links).font(.caption)
                            }
                        }
                    }
                }.padding(.top, 10)
            }
        }
        .onChange(of: searchTerms, initial: true) { _, terms in expanded = !terms.isEmpty }
    }
}

extension JournalSource {
    /// Keep timeline evidence and the source filter aligned, even on Macs
    /// without the original chat app installed.
    var sidebarIcon: SidebarIcon {
        switch self {
        case .wechat: .action(.messages)
        case .feishu: .action(.plane)
        default: DiaryActivity(rawValue: rawValue)?.sidebarIcon ?? .action(.link)
        }
    }
}

@MainActor
struct JournalSourceIcon: View {
    let source: JournalSource
    let evidence: [JournalEvidence]

    private var title: String {
        let details = evidence.filter { $0.source == source }.flatMap { row in
            [row.context].compactMap { $0 } + row.links.map(\.title)
        }
        var seen = Set<String>()
        return ([DiaryBrowser.sourceLabel(source.rawValue)] + details).filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: " · ")
    }

    private static let wechat = appIcon("com.tencent.xinWeChat")
    private static let feishu = appIcon("com.electron.lark") ?? appIcon("com.bytedance.ee.lark")

    private static func appIcon(_ bundleID: String) -> NSImage? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: app.path)
    }

    var body: some View {
        let title = self.title
        let icon = source == .wechat ? Self.wechat : source == .feishu ? Self.feishu : nil
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                source.sidebarIcon.glyph(15, selected: false)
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
                Text("来自 \(draft.day) 的日记").font(.caption).foregroundStyle(RecordTimeColor.metadata)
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

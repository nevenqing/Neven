import SwiftUI

/// A partial entry must never appear in a synced journal or mark the page as edited.
@MainActor
final class JournalInlineDraft: ObservableObject {
    @Published var item: JournalItem {
        didSet { if oldValue != item { persist() } }
    }
    @Published private(set) var error: String?

    private let day: String
    private let initialSection: JournalSection
    private let file: URL
    private var readable = true

    init(day: String, section: JournalSection?, directory: URL, documents: JournalDocumentStore) {
        precondition(JournalInput.validDay(day))
        self.day = day
        initialSection = section ?? .life
        item = JournalItem(section: section ?? .life)
        file = directory.appendingPathComponent("JournalDrafts", isDirectory: true)
            .appendingPathComponent(day + "-" + (section?.rawValue ?? "all") + ".json")
        do {
            let stored = try JSONDecoder().decode(JournalItem.self, from: Data(contentsOf: file))
            if documents.days[day]?.items.contains(where: { $0.id == stored.id }) == true {
                // Recovery after a crash between the page write and draft cleanup.
                try? FileManager.default.removeItem(at: file)
            } else {
                item = stored
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // First entry in this scope.
        } catch {
            readable = false
            self.error = "无法读取上次的草稿，原文件已保留。"
        }
    }

    var isEmpty: Bool { item.text.allSatisfy(\.isWhitespace) }

    private func persist() {
        guard readable else { return }
        do {
            let fm = FileManager.default
            if isEmpty {
                if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
            } else {
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(item).write(to: file, options: .atomic)
            }
            error = nil
        } catch {
            self.error = "草稿未写入本机，请先保存。"
        }
    }

    func submit(to documents: JournalDocumentStore) -> JournalItem? {
        guard !isEmpty else { return nil }
        var saved = item
        saved.text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard documents.insertManual(saved, day: day) else {
            error = "日记未保存，已保留输入，请重试。"
            return nil
        }
        item = JournalItem(section: initialSection)
        return saved
    }
}

@MainActor
struct JournalInlineEntry: View {
    private let day: String
    private let documents: JournalDocumentStore
    @Binding private var focus: UUID?
    private let didSave: (JournalItem) -> Void
    @StateObject private var draft: JournalInlineDraft
    private final class EditorReference { weak var field: NSTextView? }
    @State private var editor = EditorReference()

    init(day: String, section: JournalSection?, directory: URL, documents: JournalDocumentStore,
         focus: Binding<UUID?>, didSave: @escaping (JournalItem) -> Void) {
        self.day = day
        self.documents = documents
        _focus = focus
        self.didSave = didSave
        _draft = StateObject(wrappedValue: JournalInlineDraft(day: day, section: section,
                                                             directory: directory, documents: documents))
    }

    private var label: String {
        let date = DiaryBrowser.title(day).split(separator: " ").first.map(String.init) ?? day
        return "补记 " + date
    }

    var body: some View {
        if let focusID = focus {
            VStack(alignment: .leading, spacing: 4) {
                CaptureTextEditor(text: $draft.item.text, highlight: nil, save: submit, cancel: close,
                                  dismissDeadline: { _ in false }, placeholder: "写一句日记…",
                                  fontSize: 14, verticalInset: 8, focusID: focusID, heightRange: 50...146,
                                  onEditorReady: { editor.field = $0 })
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("补记日记")
                    .accessibilityIdentifier("journalInlineInput")
                if let error = draft.error {
                    Text(error).foregroundStyle(SuishouTheme.overdue).font(.caption).padding(.horizontal, 12)
                }
                HStack(spacing: 2) {
                    timeControl
                    Picker("日记类型", selection: $draft.item.section) {
                        ForEach(JournalSection.allCases) { section in
                            Text(section.rawValue).tag(section)
                        }
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                    .padding(.leading, 4)
                    .accessibilityIdentifier("journalInlineSection")
                    Spacer(minLength: 0)
                    InlineSubmitButton(enabled: !draft.isEmpty, help: "保存日记（↩ 或 ⌘↩）", action: submit)
                        .accessibilityIdentifier("journalInlineSubmit")
                }
                .buttonStyle(WorkspaceControlStyle())
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                .padding(.horizontal, 8).padding(.bottom, 7)
            }
            .foregroundStyle(SuishouTheme.ink)
            .tint(SuishouTheme.accent)
            .background(SuishouTheme.workspaceEntry, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(SuishouTheme.accent.opacity(0.35), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .onInlineClickOutside { close() }
            .onExitCommand(perform: close)
        } else {
            InlineAddStrip(label: label, hasDraft: !draft.isEmpty) { focus = UUID() }
                .accessibilityIdentifier("journalInlineAdd")
        }
    }

    @ViewBuilder private var timeControl: some View {
        if draft.item.minuteOfDay != nil {
            DatePicker("发生时间", selection: Binding(get: {
                let date = DiaryBrowser.date(day) ?? Date()
                return DiaryBrowser.calendar.date(byAdding: .minute, value: draft.item.minuteOfDay ?? 0, to: date) ?? date
            }, set: { date in
                let parts = DiaryBrowser.calendar.dateComponents([.hour, .minute], from: date)
                draft.item.minuteOfDay = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }), displayedComponents: .hourAndMinute)
            .labelsHidden().datePickerStyle(.stepperField).controlSize(.small)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .environment(\.timeZone, DiaryBrowser.calendar.timeZone)
            .accessibilityIdentifier("journalInlineTime")
            Button {
                draft.item.minuteOfDay = nil
                focus = UUID()
            } label: {
                Image(systemName: "xmark.circle.fill").frame(width: 22, height: 26)
            }
            .accessibilityLabel("清除发生时间").help("清除发生时间")
        } else {
            Button {
                let parts = DiaryBrowser.calendar.dateComponents([.hour, .minute], from: .now)
                draft.item.minuteOfDay = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            } label: {
                Image(systemName: "clock").frame(width: 26, height: 26)
            }
            .accessibilityLabel("设置发生时间").help("设置发生时间")
            .accessibilityIdentifier("journalInlineSetTime")
        }
    }

    private func close() {
        if editor.field?.hasMarkedText() != true { focus = nil }
    }

    private func submit() {
        guard editor.field?.hasMarkedText() != true, let saved = draft.submit(to: documents) else { return }
        close()
        didSave(saved)
    }
}

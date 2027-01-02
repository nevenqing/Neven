import Combine
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import Foundation

/// Keep development builds with no personal connectors out of the existing
/// application's record, attachment, clipboard and journal directories.
enum NevenStorage {
    #if BRACKET_PUBLIC_CN
    static let folder = PublicEdition.folder
    #elseif NEVEN_STANDALONE
    static let folder = "NevenStandalone"
    #else
    static let folder = "SuishouInbox"
    #endif
}

enum CaptureAttachment: Codable, Hashable, Sendable {
    case image(Data)
    case files([URL])

    var title: String {
        switch self {
        case .image: "图片"
        case .files(let urls): urls.map(\.lastPathComponent).joined(separator: "、")
        }
    }

    var count: Int {
        switch self {
        case .image: 1
        case .files(let urls): urls.count
        }
    }

    /// File names and capture timestamps describe the source, not a task deadline.
    fileprivate func isGeneratedTitle(_ text: String, origin: CaptureOrigin?) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value == title { return true }
        if case .files(let files) = self, files.contains(where: { $0.lastPathComponent == value }) { return true }
        guard value.hasPrefix("截图 "), origin == .phoneScreenshot || origin == nil else { return false }
        let phone = value.hasPrefix("截图 · ")
        let stamp = String(value.dropFirst(phone ? "截图 · ".count : "截图 ".count))
        // Match the complete generated timestamp. A renamed screenshot such as
        // “截图 · 明天核对报价” must still participate in date detection.
        let style = Date.FormatStyle(date: phone ? .abbreviated : .numeric, time: phone ? .shortened : .standard)
        if let date = try? style.parseStrategy.parse(stamp), style.format(date) == stamp { return true }
        // Synced Chinese and legacy numeric titles may use another device's locale.
        return stamp.range(of: #"^\d{4}(?:年\d{1,2}月\d{1,2}日|[-/.]\d{1,2}[-/.]\d{1,2})\s+(?:上午|下午)?\d{1,2}:\d{2}(?::\d{2})?$"#,
                           options: .regularExpression) != nil
    }
}

struct FeishuMediaReceipt: Codable, Hashable, Sendable {
    struct Item: Codable, Hashable, Identifiable, Sendable {
        enum Kind: String, Codable, Sendable {
            case image, audio, video, file

            var label: String {
                switch self {
                case .image: "图片"
                case .audio: "语音"
                case .video: "视频"
                case .file: "文件"
                }
            }
        }
        let key: String
        let kind: Kind
        let filename: String?
        var localURL: URL?
        var lastError: String?
        var transcribed: Bool? = nil
        var id: String { key }
        var title: String { filename ?? kind.label }
        var needsDownload: Bool { localURL == nil && transcribed != true }
    }
    let messageID: String
    let chatID: String
    var items: [Item]
}

/// Immutable at the point of entry. Use stable wire values, including for sources a
/// previous client doesn't yet understand. Never store a device ID or a user's name.
struct CaptureOrigin: Codable, Hashable, Sendable {
    let source: String
    let method: String

    static let macQuick = Self(source: "mac", method: "quick")
    static let macClipboard = Self(source: "mac", method: "clipboard")
    static let macSelection = Self(source: "mac", method: "selection")
    static let macDrop = Self(source: "mac", method: "drop")
    static let macMemo = Self(source: "mac", method: "memo")
    static let phoneInput = Self(source: "iphone", method: "input")
    static let phoneVoice = Self(source: "iphone", method: "voice")
    static let phoneScreenshot = Self(source: "iphone", method: "screenshot")
    static let phoneShare = Self(source: "iphone", method: "share")
    static let phoneClipboard = Self(source: "iphone", method: "clipboard")
    static let watchVoice = Self(source: "watch", method: "voice")
    static let wechatDirect = Self(source: "wechat", method: "direct")
    static let wechatGroup = Self(source: "wechat", method: "group")
    static let wechatChat = Self(source: "wechat", method: "chat")
    static let feishuMessage = Self(source: "feishu", method: "message")
    static let feishuMeeting = Self(source: "feishu", method: "meeting")
    static let feishuCalendar = Self(source: "feishu", method: "calendar")
    static let feishuJournal = Self(source: "feishu", method: "journal")
    static let recurrence = Self(source: "internal", method: "recurrence")
    static let journalTask = Self(source: "internal", method: "journalTask")
    static let assistant = Self(source: "internal", method: "assistant")
    static let migration = Self(source: "import", method: "migration")
    static let flomo = Self(source: "import", method: "flomo")
}

struct Capture: Codable, Identifiable, Hashable, Sendable {
    enum ArchivedTaskStatus: String, Codable, Hashable, Sendable {
        case abandoned, oldBackup, sourceTrash

        var label: String {
            switch self {
            case .abandoned: "已放弃"
            case .oldBackup: "历史快照"
            case .sourceTrash: "原回收站"
            }
        }
    }

    let id: UUID
    var text: String
    var kind: CaptureKind
    var link: URL?
    let createdAt: Date
    var dueDate: Date?
    var completed: Bool
    var updatedAt: Date
    var attachment: CaptureAttachment? = nil
    var dueDateIsManual: Bool? = nil
    var manualPrecision: CaptureDeadlinePrecision? = nil
    // nil follows the timed-task preference, -1 explicitly silences this task.
    var reminderMinutes: Int? = nil
    var taskMarkdown: String? = nil
    var collectionNote: String? = nil
    var noteTitle: String? = nil
    var noteMarkdown: String? = nil
    var feishuMedia: FeishuMediaReceipt? = nil
    var archivedTaskStatus: ArchivedTaskStatus? = nil
    var taskRecurrence: TaskRecurrence? = nil
    var taskRecurrenceAnchor: Date? = nil
    var taskCompletedAt: Date? = nil
    var recurringTaskSuccessorID: UUID? = nil
    var inheritedTaskTopicID: String? = nil
    var topicAssignment: CaptureTopicAssignment? = nil

    var originalTaskInput: String? = nil
    var quickMemoText: String? = nil
    var origin: CaptureOrigin? = nil
    // Keep the unedited speech recognition result, never the audio or an API credential.
    var originalTranscript: String? = nil
    // Task metadata survives a round trip through a note or bookmark.
    var taskPriority: Int? = nil
    var taskTags: [String]? = nil

    var taskPriorityLabel: String? {
        guard kind == .task else { return nil }
        switch taskPriority {
        case 1: return "低优先级"
        case 2: return "中优先级"
        case 3: return "高优先级"
        default: return nil
        }
    }

    var category: CaptureCategory {
        quickMemoText == nil ? CaptureCategory(kind: kind, hasAttachment: attachment != nil) : .idea
    }

    var hasGeneratedAttachmentTitle: Bool { attachment?.isGeneratedTitle(text, origin: origin) == true }

    var unifiedNoteText: String {
        if let quickMemoText { return quickMemoText }
        let body = noteBody
        var title = noteTitle ?? capturedNoteTitle
        if noteTitle == nil {
            if !body.isEmpty && body.hasPrefix(legacyNoteText) { title = nil }
        } else if !body.isEmpty {
            // A table or checklist keeps its first line when converted into
            // a task or bookmark. Do not prepend its derived title on return.
            let start = String(body.prefix(512)).trimmingCharacters(in: .newlines)
            if let derived = CaptureMarkdown.titleAndBody(start), derived.markdown == start, derived.title == title {
                title = nil
            }
        }
        var content = Self.memoEditorText(title: title, body: body)
        if let url = link?.absoluteString, !content.contains(url) {
            content = Self.memoEditorText(title: content, body: url)
        }
        return content
    }

    static func memoEditorText(title: String?, body: String) -> String {
        [title ?? "", body].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // Older versions split off the first table row or dropped links in
    // headings. Single and batch conversions both have the original memo.
    fileprivate mutating func prepareMemoForConversion() {
        guard let source = quickMemoText, let split = CaptureMarkdown.titleAndBody(source) else { return }
        text = split.title
        noteTitle = split.title
        noteMarkdown = split.markdown
    }

    mutating func changeCategory(to category: CaptureCategory) {
        guard self.category != category else { return }
        prepareMemoForConversion()
        let target = category.kind(for: text, link: link, hasAttachment: attachment != nil)
        carryContent(to: target)
        if category == .memo {
            quickMemoText = Self.memoEditorText(title: noteTitle ?? capturedNoteTitle, body: noteBody)
        } else {
            quickMemoText = nil
        }
        kind = target
        completed = false
        taskCompletedAt = nil
        taskRecurrence = nil
        taskRecurrenceAnchor = nil
        inheritedTaskTopicID = nil
        dueDate = nil
        dueDateIsManual = nil
        manualPrecision = nil
        reminderMinutes = nil
    }

    private var legacyNoteText: String {
        let caption = link.map { text.replacingOccurrences(of: $0.absoluteString, with: "") } ?? text
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == attachment?.title || trimmed == feishuMedia?.items.map(\.title).joined(separator: "、") {
            return ""
        }
        if case .files(let files) = attachment, files.contains(where: { $0.lastPathComponent == trimmed }) {
            return ""
        }
        return trimmed
    }

    private var legacyNoteParts: (title: String?, body: String?) {
        let content = legacyNoteText
        let lines = content.split(maxSplits: 1, whereSeparator: \.isNewline)
        guard let first = lines.first else { return (nil, nil) }
        if first.count > 80 {
            return (String(first.prefix(60)) + "…", content)
        }
        return (String(first), lines.dropFirst().first.map(String.init))
    }

    var capturedNoteTitle: String? { legacyNoteParts.title }

    var noteBody: String { noteMarkdown ?? assembledBody(legacyNoteParts.body) }

    private func assembledBody(_ legacyBody: String?) -> String {
        let parts = [legacyBody, collectionNote, taskMarkdown].compactMap { value -> String? in
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        return parts.reduce(into: [String]()) { result, value in
            if !result.contains(value) { result.append(value) }
        }.joined(separator: "\n\n")
    }

    var noteContentForSearch: [String] {
        if let noteTitle, let noteMarkdown { return [noteTitle, noteMarkdown] }
        let parts = legacyNoteParts
        return [noteTitle ?? parts.title, noteMarkdown ?? assembledBody(parts.body)].compactMap { $0 }
    }

    mutating func carryContent(to newKind: CaptureKind) {
        if kind == .task, newKind != .task {
            let lines = taskDisplayTitle.split(maxSplits: 1, whereSeparator: \.isNewline)
            noteTitle = lines.first.map(String.init)
            noteMarkdown = [lines.dropFirst().first.map(String.init), taskMarkdown]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        } else if kind != .task, newKind == .task {
            let body = noteBody
            let title = noteTitle ?? capturedNoteTitle ?? link?.absoluteString ?? attachment?.title
            if let title { text = title }
            taskMarkdown = body.isEmpty ? nil : body
        }
    }

    private var searchSource: String {
        switch origin {
        case .watchVoice: return "Apple Watch 手表录音 语音"
        case .phoneVoice: return "iPhone 手机录音 语音"
        case .phoneShare: return "iPhone 手机分享"
        case .phoneInput: return "iPhone 手机输入"
        case .phoneScreenshot: return "iPhone 手机截图"
        case .macClipboard: return "Mac 剪贴板 剪切板"
        case .phoneClipboard: return "iPhone 剪贴板 剪切板"
        case .macQuick, .macMemo: return "Mac 括号清单"
        case .macDrop: return "Mac 拖入"
        case .macSelection: return "Mac 选中文字"
        case .journalTask: return "日记"
        case .feishuMessage, .feishuCalendar, .feishuMeeting, .feishuJournal: return "飞书"
        case .wechatChat, .wechatGroup, .wechatDirect: return "微信"
        default: return ""
        }
    }

    func matchesSearch(_ terms: [String], extraFields: [String] = []) -> Bool {
        guard !terms.isEmpty else { return true }
        var fields = kind == .task ? [text, taskMarkdown ?? ""] : noteContentForSearch
        if let label = taskPriorityLabel { fields.append(label) }
        if kind == .task, let taskTags {
            for tag in taskTags { fields.append("#" + tag) }
        }
        var parsedTitle: String?
        return terms.allSatisfy { term in
            if fields.contains(where: { !$0.isEmpty && $0.localizedStandardContains(term) }) ||
                link?.absoluteString.localizedStandardContains(term) == true ||
                extraFields.contains(where: { $0.localizedStandardContains(term) }) ||
                (!searchSource.isEmpty && searchSource.localizedStandardContains(term)) ||
                attachment?.title.localizedStandardContains(term) == true { return true }
            // Stripping an inferred date can join two parts of a task title.
            // Only reparse on a possible cross-boundary hit. Both ends must
            // already be in the original title, even if the middle was removed.
            guard kind == .task, dueDate != nil, dueDateIsManual != true,
                  let first = term.first, let last = term.last, term.utf8.count > first.utf8.count,
                  text.localizedStandardContains(String(first)), text.localizedStandardContains(String(last))
            else { return false }
            if parsedTitle == nil { parsedTitle = taskDisplayTitle }
            return parsedTitle?.localizedStandardContains(term) == true
        }
    }

    func searchExcerpt(primary: String, terms: [String], extraFields: [String] = []) -> String? {
        guard !terms.isEmpty else { return nil }
        let missing = terms.filter { !primary.localizedStandardContains($0) }
        if missing.isEmpty {
            // Show the end of a truncated title when it contains the match.
            guard let hit = InboxSearchMatch.excerpt(in: [primary], terms: terms),
                  hit.hasPrefix("…"), hit != primary else { return nil }
            return hit
        }
        let content = kind == .task ? [taskMarkdown ?? "", text] : noteContentForSearch
        let fields = content + [attachment?.title, link?.absoluteString].compactMap { $0 } + extraFields
        guard let hit = InboxSearchMatch.excerpt(in: fields.filter { $0 != primary }, terms: missing) else { return nil }
        if let plain = CaptureMarkdown.listPreview(in: hit, excluding: primary),
           missing.contains(where: { plain.localizedStandardContains($0) }) { return plain }
        return hit
    }

    var taskDisplayTitle: String {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind == .task, let dueDate, dueDateIsManual != true, !hasGeneratedAttachmentTitle,
              let match = CaptureClassifier.detectedDeadline(in: text, capturedAt: createdAt, defaultDay: dueDate),
              match.date == dueDate || Calendar.current.startOfDay(for: match.date) == dueDate else {
            return original
        }
        var before = String(text[..<match.range.lowerBound])
            .replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        var after = String(text[match.range.upperBound...])
            .replacingOccurrences(of: #"^\s+"#, with: "", options: .regularExpression)
        if (before.hasSuffix("（") && after.hasPrefix("）")) || (before.hasSuffix("(") && after.hasPrefix(")")) {
            before.removeLast()
            after.removeFirst()
        }
        before = before.replacingOccurrences(of: #"[\s，,、；;：:]+$"#, with: "", options: .regularExpression)
        after = after.replacingOccurrences(of: #"^\s*(?:之前|以前|截止|前(?!往|去|后|面|方|进))?[\s，,、；;：:]*"#,
                                           with: "", options: .regularExpression)
        let prefix = ["在", "于", "於", "by", "on", "任务", "待办"].contains(before) ? "" : before
        let needsSpace = prefix.range(of: #"[a-z0-9]$"#, options: .regularExpression) != nil
            && after.range(of: #"^[a-z0-9]"#, options: .regularExpression) != nil
        let title = (prefix + (needsSpace ? " " : "") + after).trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? original : title
    }
}

enum InboxSearchMatch {
    // Linear, stable buckets keep the existing list order for ties. Never
    // evaluate a display title repeatedly inside a sort comparator.
    static func ranked(_ records: [Capture], terms: [String], title: (Capture) -> String) -> [Capture] {
        guard !terms.isEmpty, records.count > 1 else { return records }
        let phrase = terms.joined(separator: " ")
        // Bucket indices, not whole records. A broad match may include the
        // entire library and need no rearrangement at all.
        var exact: [Int] = [], headings: [Int] = [], others: [Int] = []
        var alreadyOrdered = true
        for index in records.indices {
            let heading = title(records[index])
            let hit = heading.localizedStandardRange(of: phrase)
            if let hit, hit.lowerBound == heading.startIndex, hit.upperBound == heading.endIndex {
                if !headings.isEmpty || !others.isEmpty { alreadyOrdered = false }
                exact.append(index)
            } else if hit != nil || (terms.count > 1 && terms.allSatisfy({ heading.localizedStandardContains($0) })) {
                if !others.isEmpty { alreadyOrdered = false }
                headings.append(index)
            } else {
                others.append(index)
            }
        }
        guard !alreadyOrdered else { return records }
        return (exact + headings + others).map { records[$0] }
    }

    static func excerpt(in fields: [String], terms: [String]) -> String? {
        for field in fields where !field.isEmpty {
            let hits = terms.compactMap { field.localizedStandardRange(of: $0) }
            guard let hit = hits.min(by: { $0.lowerBound < $1.lowerBound }) else { continue }
            // Bound contextual work to the visible neighborhood. Splitting
            // an entire long Markdown note for every displayed hit is costly.
            let before = field[..<hit.lowerBound].suffix(9)
            let after = field[hit.upperBound...].prefix(48)
            let start = before.lastIndex(where: \.isNewline).map { field.index(after: $0) } ?? before.startIndex
            let end = after.firstIndex(where: \.isNewline) ?? after.endIndex
            let left = start == field.startIndex || field[field.index(before: start)].isNewline ? "" : "…"
            let right = end == field.endIndex || field[end].isNewline ? "" : "…"
            return left + field[start..<end] + right
        }
        return nil
    }
}

struct CaptureDeletion: Codable, Hashable, Sendable {
    // Keep attribution only, never deleted text, links or attachments.
    struct Collection: Codable, Hashable, Sendable {
        let date: Date
        let origin: CaptureOrigin
    }
    var identity: Self { Self(id: id, updatedAt: updatedAt) }
    var collection: Collection? = nil
    let id: UUID
    let updatedAt: Date
}

enum TrashRetention {
    static let days = 30

    static func expires(_ deletedAt: Date) -> Date {
        deletedAt.addingTimeInterval(TimeInterval(days) * 86_400)
    }
}

struct DeletedCapture: Codable, Equatable, Identifiable, Sendable {
    let record: Capture
    let deletedAt: Date
    var batchID: UUID? = nil
    var id: UUID { record.id }

    var expiresAt: Date { TrashRetention.expires(deletedAt) }
    var isRecoverable: Bool { expiresAt > Date() }
}

struct DeleteUndoNotice: Equatable {
    let deleted: DeletedCapture
    let ids: Set<UUID>
    let deadline: Date
}

struct TaskCompletionUndo: Equatable {
    let taskID: UUID
    let completedAt: Date
    let offeredAt: Date
    let successorID: UUID?
}

struct TaskPostponement: Identifiable {
    let id = UUID()
    let offeredAt = Date()
    fileprivate let originals: [UUID: Capture]
    fileprivate let revisions: [UUID: Date]
    var count: Int { revisions.count }
}

struct NoteConversionUndo {
    fileprivate let originals: [Capture]
    fileprivate let converted: [UUID: Capture]

    var ids: Set<UUID> { Set(converted.keys) }
}

struct AttachmentRemovalUndo {
    let recordID: UUID
    let previousAttachment: CaptureAttachment
    let remainingAttachment: CaptureAttachment?
    let removedAt = Date()
}

struct CaptureDocument: Codable, Equatable, Sendable {
    var records: [Capture] = []
    var deletions: [CaptureDeletion] = []
    // The folder exchange carries records and tombstones, never the local trash snapshots.
    var recentDeletions: [DeletedCapture]?

    mutating func retainCollectionHistory() {
        guard let trash = recentDeletions, !trash.isEmpty else { return }
        let byID = Dictionary(trash.map { ($0.id, $0.record) }, uniquingKeysWith: { first, _ in first })
        for i in deletions.indices where deletions[i].collection == nil {
            if let r = byID[deletions[i].id], let origin = r.origin {
                deletions[i].collection = .init(date: r.createdAt, origin: origin)
            }
        }
    }
}

// A small edit must still atomically replace the entire file before we publish
// the change. Reuse only the JSON for unchanged runs of records in that file.
// The cache belongs to the last successful write and never goes to disk.
private struct CaptureFilePages {
    private static let pageSize = 128
    private static let limit = 8 * 1024 * 1024
    private var pages: [Int: Page] = [:]

    private struct Page {
        private(set) var data: Data
        let jsonSize: Int
        private var triedCompression = false

        init(_ json: Data) {
            data = json
            jsonSize = json.count
        }

        // Reconsider raw pages as the library grows. Try at most once per
        // version, and avoid compressing large blobs such as embedded photos.
        mutating func compressIfNeeded(target: Int) {
            guard !triedCompression, jsonSize > target, jsonSize <= 256 * 1024 else { return }
            triedCompression = true
            if let packed = try? (data as NSData).compressed(using: .lz4), packed.length < jsonSize {
                data = Data(bytes: packed.bytes, count: packed.length)
            }
        }

        var json: Data? {
            if data.count == jsonSize { return data }
            guard let raw = try? (data as NSData).decompressed(using: .lz4),
                  raw.length == jsonSize else { return nil }
            return raw as Data
        }
    }

    mutating func write(_ next: CaptureDocument, replacing old: CaptureDocument, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let staged = try encodePages(next, replacing: old, using: encoder)
        let bytes = try staged?.bytes ?? encoder.encode(next)
        try bytes.write(to: url, options: .atomic)
        pages = staged?.pages ?? [:]
    }

    private func encodePages(_ next: CaptureDocument, replacing old: CaptureDocument,
                             using encoder: JSONEncoder) throws -> (bytes: Data, pages: [Int: Page])? {
        guard next.records.count >= 4 * Self.pageSize else { return nil }
        // Let Codable write every other field (including the local trash).
        // Splice in the array only if its empty placeholder is unambiguous.
        var shell = next
        shell.records = []
        let envelope = try encoder.encode(shell)
        let placeholder = Data(#""records":[]"#.utf8)
        guard let slot = envelope.range(of: placeholder),
              slot == envelope.range(of: placeholder, options: .backwards) else { return nil }
        var bytes = Data()
        let cachedSize = pages.values.reduce(0) { $0 + $1.jsonSize }
        bytes.reserveCapacity(envelope.count + min(cachedSize, 4 * Self.limit))
        bytes.append(envelope.prefix(slot.upperBound - 1))
        var staged = [Int: Page]()
        let pageCount = (next.records.count + Self.pageSize - 1) / Self.pageSize
        let target = Self.limit / pageCount
        var remaining = Self.limit
        for start in stride(from: 0, to: next.records.count, by: Self.pageSize) {
            let end = min(start + Self.pageSize, next.records.count)
            let range = start..<end
            let json: Data
            var page: Page
            // Filing can change with no updatedAt change. Compare the entire
            // value, and never reuse an old page with a different length.
            if let cached = pages[start], end == min(start + Self.pageSize, old.records.count),
               next.records[range].elementsEqual(old.records[range]), let raw = cached.json {
                page = cached
                json = raw
            } else {
                json = try encoder.encode(Array(next.records[range]))
                guard json.first == UInt8(ascii: "["), json.last == UInt8(ascii: "]") else { return nil }
                page = Page(json)
            }
            if start > 0 { bytes.append(UInt8(ascii: ",")) }
            bytes.append(json.dropFirst().dropLast())
            guard remaining >= 1024 else { continue }
            page.compressIfNeeded(target: target)
            if page.data.count <= remaining {
                staged[start] = page
                remaining -= page.data.count
            }
        }
        bytes.append(envelope[(slot.upperBound - 1)...])
        return (bytes, staged)
    }
}

@MainActor
final class CaptureStore: ObservableObject {
    @Published private(set) var records: [Capture] = [] {
        didSet { recordsRevision &+= 1 }
    }
    private(set) var recordsRevision: UInt64 = 0
    @Published private(set) var errorMessage: String?
    @Published private(set) var recentlyDeleted: [DeletedCapture] = []
    @Published private(set) var undoDeletion: DeleteUndoNotice?
    @Published private(set) var attachmentRemovalUndo: AttachmentRemovalUndo?
    @Published private(set) var filingReceipts: [CaptureCategory: FilingReceipt] = [:]
    @Published private(set) var undoCompletion: TaskCompletionUndo?
    private struct DeletionBatch {
        var tombstones: [CaptureDeletion]
        let removedAt: Date
    }
    private var deletionHistory: [DeletionBatch] = []
    private var undoTimeout: Task<Void, Never>?
    private var completionUndoTimeout: Task<Void, Never>?
    struct CompletionAction {
        let notice: TaskCompletionUndo
        fileprivate let revision: Date
    }
    // One transient stack per burst of checkmarks. Never retain task bodies.
    private var completionHistory: [CompletionAction] = []
    // An already-open native menu may outlive its last visible notice.
    private var expiredCompletionAction: CompletionAction?
    var onLocalSyncChange: (() -> Void)?
    var onNewNote: ((Capture, String?) -> Void)?
    var recurringTaskTopic: ((Capture) -> String?)?
    var localDirectory: URL { fileURL.deletingLastPathComponent() }

    // Build membership indexes only for consumers that need them (e.g. a batch
    // of Watch receipts). Always invalidate on replacement, even at equal count.
    private var processedIDCache: Set<UUID>?
    private var deletedIDCache: Set<UUID>?
    private var document = CaptureDocument() {
        didSet {
            processedIDCache = nil
            deletedIDCache = nil
        }
    }
    private let fileURL: URL
    private var filePages = CaptureFilePages()
    private var canWrite = false
    var readableRecords: [Capture]? { canWrite ? records : nil }

    init(fileURL: URL? = nil) {
        let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.fileURL = fileURL ?? supportDirectory
            .appendingPathComponent(NevenStorage.folder, isDirectory: true)
            .appendingPathComponent("captures.json", isDirectory: false)
        load()
    }

    @discardableResult
    func add(
        _ text: String,
        link: URL? = nil,
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        kindOverride: CaptureKind? = nil,
        attachment: CaptureAttachment? = nil,
        inferDueDate: Bool = true,
        fallbackDueDate: Date? = nil,
        fallbackPrecision: CaptureDeadlinePrecision? = nil,
        reminderMinutes: Int? = nil,
        feishuMedia: FeishuMediaReceipt? = nil,
        taskRecurrence: TaskRecurrence? = nil,
        formattedBody: (title: String, markdown: String)? = nil,
        topicID: String? = nil,
        quickMemoText: String? = nil,
        origin: CaptureOrigin? = nil
    ) -> Capture? {
        if let existing = records.first(where: { $0.id == id }) {
            return existing
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let validLink = CaptureClassifier.validWebURL(link)
        let content = trimmed.isEmpty ? (validLink?.absoluteString ?? attachment?.title ?? "") : text
        guard !content.isEmpty else { return nil }
        guard !document.deletions.contains(where: { $0.id == id }) else { return nil }
        // A file-only capture can use the filename as its display title. Its
        // timestamp is metadata, not a task deadline. Keep any selected day.
        let attachmentTitle = attachment.map { trimmed.isEmpty || $0.isGeneratedTitle(trimmed, origin: origin) } ?? false
        let inferDate = inferDueDate && !attachmentTitle
        // Explicit capture already knows the destination. Only smart capture
        // needs language normalization, intent detection and classification.
        let kind: CaptureKind
        let source: URL?
        let match: CaptureClassifier.DeadlineMatch?
        func deadline() -> CaptureClassifier.DeadlineMatch? {
            CaptureClassifier.detectedDeadline(in: content, capturedAt: capturedAt, defaultDay: fallbackDueDate)
        }
        if let preset = kindOverride ?? (attachment == nil ? nil : .article) {
            kind = preset
            source = validLink ?? CaptureClassifier.foundLink(in: content)
            match = preset == .task && inferDate ? deadline() : nil
        } else {
            let inferred = CaptureClassifier.classify(content, link: validLink, capturedAt: capturedAt)
            kind = inferred.kind
            source = inferred.link
            // A bare clock is relative to the selected day, if there is one.
            match = kind == .task && inferDate ? (fallbackDueDate == nil ? inferred.deadline : deadline()) : nil
        }
        let detected = match?.date
        let dueDate = kind == .task ? detected ?? fallbackDueDate.map {
            (fallbackPrecision ?? .allDay).date(on: $0, clock: $0)
        } : nil
        let recurrence = dueDate == nil ? nil : (taskRecurrence ?? match?.recurrence(in: content))
        let capture = Capture(
            id: id, text: formattedBody?.title ?? content, kind: kind, link: source,
            createdAt: capturedAt, dueDate: dueDate, completed: false, updatedAt: Date(), attachment: attachment,
            dueDateIsManual: kind == .task && (!inferDate || (detected == nil && fallbackDueDate != nil)) ? true : nil,
            manualPrecision: dueDate != nil && detected == nil ? fallbackPrecision : nil,
            reminderMinutes: dueDate == nil ? nil : reminderMinutes ?? TaskAlertPlan.intent(content),
            taskMarkdown: kind == .task ? formattedBody?.markdown : nil,
            noteTitle: kind == .task ? nil : formattedBody?.title,
            noteMarkdown: kind == .task ? nil : formattedBody?.markdown,
            feishuMedia: feishuMedia, taskRecurrence: recurrence,
            taskRecurrenceAnchor: recurrence == nil ? nil : dueDate,
            topicAssignment: topicID.map { .init(category: quickMemoText == nil ? CaptureCategory(kind: kind, hasAttachment: attachment != nil) : .idea,
                                                 topicID: $0, changedAt: Date()) },
            originalTaskInput: match != nil || (kind == .task && origin == .watchVoice) ? content : nil,
            quickMemoText: quickMemoText, origin: origin
        )
        var next = document
        next.records.append(capture)
        guard commit(next) else { return nil }
        if capture.category == .idea {
            onNewNote?(capture, nil)
        }
        return capture
    }

    /// A model response may arrive after an edit, move, sync or deletion. Never resurrect a stale snapshot.
    @discardableResult
    func applyNoteEnrichment(to expected: Capture, title: String?, corrected: String?, transcript: String?) -> Bool {
        guard expected.category == .idea, records.contains(expected), title != nil || corrected != nil else { return false }
        var content = expected.unifiedNoteText
        if let corrected {
            guard let transcript, !transcript.isEmpty, content.hasSuffix(transcript) else { return false }
            content = String(content.dropLast(transcript.count)) + corrected
        }
        if let title { content = Capture.memoEditorText(title: title, body: content) }
        let parts = CaptureMarkdown.titleAndBody(content)
        return mutate(expected.id) { record in
            if corrected != nil {
                record.originalTranscript = [record.originalTranscript, transcript].compactMap { $0 }.joined(separator: "\n\n")
            }
            record.text = parts?.title ?? content
            record.noteTitle = record.text
            record.noteMarkdown = parts?.markdown ?? ""
            if record.quickMemoText != nil { record.quickMemoText = content }
        }
    }

    @discardableResult
    func moveToTopic(_ id: UUID, category: CaptureCategory, topicID: String?, catalog: CaptureBrowseCatalog?) -> Bool {
        guard let index = document.records.firstIndex(where: { $0.id == id }), document.records[index].category == category else {
            errorMessage = "记录的类型或状态已变化，请重新选择。"
            return false
        }
        if let topicID, catalog?.containsTopic(topicID, in: category) != true {
            errorMessage = "这个分类已移除，请重新选择。"
            return false
        }
        let record = document.records[index]
        let prior = max(record.topicAssignment?.changedAt ?? .distantPast,
                        catalog?.membershipDates?[category.rawValue]?[id.uuidString] ?? .distantPast)
        var next = document
        next.records[index].topicAssignment = .init(category: category, topicID: topicID, changedAt: timestamp(after: prior))
        // Filing and editing text have independent clocks. A concurrent move must not replace a newer title.
        return commit(next)
    }

    var collectionDeletions: [CaptureDeletion] { document.deletions }

    func wasDeleted(_ id: UUID) -> Bool {
        if let deletedIDCache { return deletedIDCache.contains(id) }
        let ids = Set(document.deletions.lazy.map(\.id))
        deletedIDCache = ids
        return ids.contains(id)
    }

    /// An outbox item may have been committed before the app could remove its file.
    func hasProcessed(_ id: UUID) -> Bool { processedIDs.contains(id) }

    var processedIDs: Set<UUID> {
        if let processedIDCache { return processedIDCache }
        var ids = Set<UUID>(minimumCapacity: document.records.count + document.deletions.count)
        ids.formUnion(document.records.lazy.map(\.id))
        ids.formUnion(document.deletions.lazy.map(\.id))
        processedIDCache = ids
        return ids
    }

    enum VoiceTaskError: LocalizedError {
        case invalid, processed, missingTopic, save

        var errorDescription: String? {
            switch self {
            case .invalid: "请检查任务标题和选项，每次可保存 1 至 20 条任务。"
            case .processed: "这段录音已处理，未重复添加。"
            case .missingTopic: "有分类已被移除，请重新选择或改为待分类。"
            case .save: "本次任务未保存，请稍后重试。"
            }
        }
    }

    // Use the recording ID on the first retained task. A crash between the
    // atomic write and audio cleanup cannot replay even a reordered preview.
    func addVoiceTasks(_ tasks: [Capture], recordingID: UUID, catalog: CaptureBrowseCatalog?) throws -> [Capture] {
        guard (1...20).contains(tasks.count), tasks.first?.id == recordingID else { throw VoiceTaskError.invalid }
        var ids = Set<UUID>()
        for task in tasks {
            guard task.kind == .task, task.category == .task, task.origin == .phoneVoice,
                  !task.completed, task.archivedTaskStatus == nil,
                  !task.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (0...3).contains(task.taskPriority ?? 0), ids.insert(task.id).inserted else {
                throw VoiceTaskError.invalid
            }
            if let assignment = task.topicAssignment {
                guard assignment.category == .task else { throw VoiceTaskError.invalid }
                if let id = assignment.topicID, catalog?.containsTopic(id, in: .task) != true {
                    throw VoiceTaskError.missingTopic
                }
            }
        }
        guard processedIDs.isDisjoint(with: ids) else { throw VoiceTaskError.processed }
        var next = document
        next.records.append(contentsOf: tasks)
        guard commit(next) else { throw VoiceTaskError.save }
        return tasks
    }

    func importRecords(_ incoming: [Capture]) -> Int? {
        var knownIDs = processedIDs
        let newRecords = incoming.filter { knownIDs.insert($0.id).inserted }
        guard !newRecords.isEmpty else { return 0 }

        var next = document
        next.records.append(contentsOf: newRecords)
        return commit(next) ? newRecords.count : nil
    }

    @discardableResult
    func setCategory(_ category: CaptureCategory, for id: UUID) -> Bool {
        mutate(id) { capture in
            guard capture.category != category else { return }
            let wasMemo = capture.quickMemoText != nil
            if category == .memo || wasMemo {
                capture.changeCategory(to: category)
                if category == .task { capture.dueDateIsManual = true }
            } else {
                Self.changeKind(of: &capture, to: category.kind(for: capture.text, link: capture.link, hasAttachment: capture.attachment != nil))
            }
        }
    }

    func convertNotesToTasks(_ ids: Set<UUID>) -> NoteConversionUndo? {
        var next = document
        let indices = next.records.indices.filter { ids.contains(next.records[$0].id) && next.records[$0].category == .idea }
        guard !indices.isEmpty, indices.count == ids.count else { return nil }
        let originals = indices.map { next.records[$0] }
        var converted: [UUID: Capture] = [:]
        for index in indices {
            let stamp = timestamp(after: next.records[index].updatedAt)
            Self.changeKind(of: &next.records[index], to: .task)
            next.records[index].updatedAt = stamp
            converted[next.records[index].id] = next.records[index]
        }
        return commit(next) ? NoteConversionUndo(originals: originals, converted: converted) : nil
    }

    func undoNoteConversion(_ undo: NoteConversionUndo) -> Bool {
        let originals = Dictionary(uniqueKeysWithValues: undo.originals.map { ($0.id, $0) })
        var next = document
        let indices = next.records.indices.filter { originals[next.records[$0].id] != nil }
        guard indices.count == originals.count, indices.allSatisfy({ index in
            var task = next.records[index]
            guard let expected = undo.converted[task.id] else { return false }
            task.updatedAt = expected.updatedAt
            return task == expected
        }) else {
            errorMessage = "这批任务中有记录在转换后被修改或删除，无法整批撤销。"
            return false
        }
        for index in indices {
            let current = next.records[index]
            guard var original = originals[current.id] else { return false }
            original.updatedAt = timestamp(after: current.updatedAt)
            next.records[index] = original
        }
        return commit(next)
    }

    private static func changeKind(of capture: inout Capture, to kind: CaptureKind) {
        guard capture.kind != kind else { return }
        capture.prepareMemoForConversion()
        capture.carryContent(to: kind)
        capture.quickMemoText = nil
        capture.kind = kind
        capture.completed = false
        capture.taskCompletedAt = nil
        capture.taskRecurrence = nil
        capture.taskRecurrenceAnchor = nil
        capture.inheritedTaskTopicID = nil
        let fileTitle = kind == .task && capture.hasGeneratedAttachmentTitle
        capture.dueDateIsManual = fileTitle ? true : nil
        capture.manualPrecision = nil
        capture.reminderMinutes = nil
        capture.dueDate = kind == .task && !fileTitle
            ? CaptureClassifier.dueDate(in: capture.text, capturedAt: capture.createdAt)
            : nil
    }

    @discardableResult
    func update(_ revised: Capture, preserveDueDate: Bool? = nil, recordAttachmentRemoval: Bool = false,
                preserveLink: Bool = false) -> Bool {
        guard let previous = records.first(where: { $0.id == revised.id }) else { return false }
        let trimmed = revised.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = preserveLink || (revised.kind != previous.kind && revised.link == previous.link)
            ? CaptureClassifier.validWebURL(revised.link) : editedLink(revised, previous: previous)
        guard revised.category == .idea || !trimmed.isEmpty || link != nil || revised.attachment != nil
                || revised.noteTitle?.isEmpty == false || revised.noteMarkdown?.isEmpty == false else { return false }
        let deadline = editedDeadline(revised, previous: previous, preserveDueDate: preserveDueDate)
        // A Feishu attachment may finish while an editor holds its original draft.
        let originalDownloads = Set(revised.feishuMedia?.items.compactMap(\.localURL) ?? [])
        let concurrentDownloads = previous.feishuMedia?.items.compactMap(\.localURL).filter { !originalDownloads.contains($0) } ?? []
        let mergedAttachment: CaptureAttachment?
        do {
            mergedAttachment = try appendingFiles(concurrentDownloads, to: revised.attachment, recordID: revised.id)
        } catch {
            errorMessage = "无法同时保存编辑内容和飞书附件，请重试。"
            return false
        }
        let saved = mutate(revised.id) { capture in
            capture.text = trimmed.isEmpty && revised.category != .idea ? (link?.absoluteString ?? revised.attachment?.title ?? "") : revised.text
            capture.kind = revised.kind
            capture.link = link
            capture.attachment = mergedAttachment
            capture.taskMarkdown = revised.taskMarkdown
            capture.taskPriority = revised.taskPriority
            capture.taskTags = revised.taskTags
            capture.collectionNote = revised.collectionNote
            capture.noteTitle = revised.noteTitle
            capture.noteMarkdown = revised.noteMarkdown
            capture.quickMemoText = revised.quickMemoText
            if revised.category == .idea, previous.quickMemoText != nil,
               previous.noteTitle != revised.noteTitle || previous.noteBody != revised.noteBody {
                capture.quickMemoText = Capture.memoEditorText(title: revised.noteTitle, body: revised.noteBody)
            }
            capture.dueDate = deadline.date
            capture.reminderMinutes = deadline.date == nil ? nil : revised.reminderMinutes
            capture.manualPrecision = deadline.isManual == true && deadline.date != nil ? revised.manualPrecision : nil
            capture.dueDateIsManual = deadline.isManual
            capture.taskRecurrence = deadline.date == nil ? nil : revised.taskRecurrence
            capture.taskRecurrenceAnchor = capture.taskRecurrence == nil ? nil : revised.taskRecurrenceAnchor ?? deadline.date
            if revised.kind != .task {
                capture.taskCompletedAt = nil
                capture.inheritedTaskTopicID = nil
            }
            // Completion can change from the menu bar while this editor holds an older snapshot.
            capture.completed = revised.kind == .task && (previous.kind == .task ? previous.completed : revised.completed)
        }
        if saved, recordAttachmentRemoval, let original = previous.attachment, original != mergedAttachment {
            attachmentRemovalUndo = AttachmentRemovalUndo(recordID: revised.id, previousAttachment: original,
                                                          remainingAttachment: mergedAttachment)
        }
        return saved
    }

    func repairFeishuFormatting(for id: UUID, original: String, title: String, markdown: String) -> Bool {
        mutate(id) { capture in
            let hasOriginalText = capture.text == original
            if capture.kind == .task {
                let hasOriginalBody = capture.taskMarkdown == original
                // A record converted from a note can carry the old auto-shortened note title.
                let hasGeneratedTitle = hasOriginalBody && original.count > 80 &&
                    capture.text == String(original.prefix(60)) + "…"
                if hasOriginalText || hasGeneratedTitle { capture.text = title }
                if hasOriginalBody || (hasOriginalText && capture.taskMarkdown == nil) {
                    capture.taskMarkdown = markdown
                }
            } else {
                if hasOriginalText {
                    if capture.noteTitle == nil || capture.noteTitle == capture.capturedNoteTitle {
                        capture.noteTitle = title
                    }
                    capture.text = title
                    if capture.noteMarkdown == nil {
                        let extra = [capture.collectionNote, capture.taskMarkdown].compactMap { $0 }
                            .filter { !$0.isEmpty && $0 != original && $0 != markdown }
                        capture.noteMarkdown = ([markdown] + extra).joined(separator: "\n\n")
                    }
                }
                if capture.noteMarkdown == original { capture.noteMarkdown = markdown }
            }
        }
    }

    @discardableResult
    func applyFeishuMedia(_ receipt: FeishuMediaReceipt, for id: UUID, adding urls: [URL] = []) -> Bool {
        guard let record = records.first(where: { $0.id == id }) else { return false }
        do {
            var attachment = try appendingFiles(urls, to: record.attachment, recordID: id)
            if !urls.isEmpty, case .files(let files) = attachment {
                // Keep a mixed post's original attachment order when an earlier download succeeds on retry.
                let sourceOrder = receipt.items.compactMap(\.localURL)
                let attached = Set(files)
                let remote = Set(sourceOrder)
                var ordered = sourceOrder.filter(attached.contains).makeIterator()
                attachment = .files(files.map { remote.contains($0) ? ordered.next() ?? $0 : $0 })
            }
            return mutate(id) { capture in
                capture.feishuMedia = receipt
                capture.attachment = attachment
            }
        } catch {
            errorMessage = "无法把飞书附件加入这条记录，请重试。"
            return false
        }
    }

    private func appendingFiles(_ urls: [URL], to attachment: CaptureAttachment?, recordID: UUID) throws -> CaptureAttachment? {
        guard !urls.isEmpty else { return attachment }
        var files: [URL] = []
        switch attachment {
        case .none: break
        case .files(let current): files = current
        case .image(let bytes):
            // Preserve the user's existing image when the first remote file arrives.
            let directory = fileURL.deletingLastPathComponent().appendingPathComponent("Imports/Feishu/\(recordID)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            let typeID = CGImageSourceCreateWithData(bytes as CFData, nil).flatMap { CGImageSourceGetType($0) } as String?
            let ext = typeID.flatMap { UTType($0)?.preferredFilenameExtension } ?? "img"
            let file = directory.appendingPathComponent("图片-\(digest).\(ext)")
            if !FileManager.default.fileExists(atPath: file.path) { try bytes.write(to: file, options: .atomic) }
            files = [file]
        }
        var seen = Set(files)
        return .files(files + urls.filter { seen.insert($0).inserted })
    }

    @discardableResult
    func setTaskMarkdown(_ markdown: String?, for id: UUID) -> Bool {
        guard records.contains(where: { $0.id == id && $0.kind == .task }) else { return false }
        return mutate(id) { $0.taskMarkdown = markdown?.isEmpty == false ? markdown : nil }
    }

    private func editedLink(_ revised: Capture, previous: Capture) -> URL? {
        if revised.link != previous.link { return CaptureClassifier.validWebURL(revised.link) }
        guard revised.text != previous.text else { return CaptureClassifier.validWebURL(previous.link) }
        if let detected = CaptureClassifier.foundLink(in: revised.text) { return detected }
        return CaptureClassifier.foundLink(in: previous.text) == previous.link ? nil : CaptureClassifier.validWebURL(previous.link)
    }

    private func editedDeadline(
        _ revised: Capture, previous: Capture, preserveDueDate: Bool?
    ) -> (date: Date?, isManual: Bool?) {
        guard revised.kind == .task else { return (nil, nil) }
        let dateWasEdited = revised.dueDate != previous.dueDate
        if preserveDueDate ?? (dateWasEdited && previous.kind == .task) {
            return (revised.dueDate, true)
        }
        guard revised.text != previous.text || previous.kind != .task else {
            return (previous.dueDate, previous.dueDateIsManual)
        }
        if preserveDueDate == nil, previous.kind == .task {
            let detectedPrevious = CaptureClassifier.dueDate(in: previous.text, capturedAt: previous.createdAt, defaultDay: previous.dueDate)
            if previous.dueDateIsManual == true ||
                (previous.dueDate != detectedPrevious && previous.dueDate != detectedPrevious.map(Calendar.current.startOfDay(for:))) {
                return (previous.dueDate, true)
            }
        }
        if revised.hasGeneratedAttachmentTitle { return (nil, true) }
        let inferred = CaptureClassifier.dueDate(in: revised.text, capturedAt: revised.createdAt, defaultDay: previous.dueDate)
        return (inferred, nil)
    }

    @discardableResult
    func rescheduleTask(_ id: UUID, to date: Date?, precision: CaptureDeadlinePrecision? = nil,
                        calendar: Calendar = .current) -> Bool {
        guard var task = records.first(where: { $0.id == id }),
              task.kind == .task, task.archivedTaskStatus == nil, !task.completed else { return false }
        let previous = task
        task.applyWorkspaceSchedule(date, recurrence: task.taskRecurrence, precision: precision, calendar: calendar)
        return task == previous || update(task, preserveDueDate: true, preserveLink: true)
    }

    // The drag carries only the identity and revision at lift time. Commit once on drop.
    func moveWeekTask(_ id: UUID, revision: Date, to day: Date?,
                      calendar: Calendar = .current) -> TaskPostponement? {
        var next = document
        guard let i = next.records.firstIndex(where: { $0.id == id }) else { return nil }
        let original = next.records[i]
        guard original.kind == .task, !original.completed, original.archivedTaskStatus == nil,
              original.updatedAt == revision, day != nil || original.taskRecurrence == nil,
              original.dueDate.map(calendar.startOfDay(for:)) != day.map(calendar.startOfDay(for:)) else { return nil }
        if let day, let end = original.taskRecurrence?.endDate,
           calendar.compare(day, to: end, toGranularity: .day) == .orderedDescending { return nil }
        next.records[i].applyWorkspaceSchedule(day, recurrence: original.taskRecurrence, calendar: calendar)
        let stamp = timestamp(after: revision)
        next.records[i].updatedAt = stamp
        guard commit(next) else { return nil }
        return TaskPostponement(originals: [id: original], revisions: [id: stamp])
    }

    // Commit the visible group once. If another device changed it while the sheet
    // was open, leave the entire group as it is and ask for a fresh selection.
    func postponeOverdue(_ selection: [UUID: Date], to date: Date,
                         now: Date = Date(), calendar: Calendar = .current) -> TaskPostponement? {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        guard !selection.isEmpty, day >= today else { return nil }
        var next = document
        var originals: [UUID: Capture] = [:]
        var revisions: [UUID: Date] = [:]
        for index in next.records.indices {
            let task = next.records[index]
            guard selection[task.id] == task.updatedAt,
                  task.kind == .task, !task.completed, task.archivedTaskStatus == nil,
                  let due = task.dueDate, due < today else { continue }
            originals[task.id] = task
            next.records[index].applyWorkspaceSchedule(day, recurrence: task.taskRecurrence, calendar: calendar)
            let stamp = timestamp(after: task.updatedAt)
            next.records[index].updatedAt = stamp
            revisions[task.id] = stamp
        }
        guard revisions.count == selection.count else {
            errorMessage = "逾期列表有变化，这次没有顺延。请重新选择。"
            return nil
        }
        guard commit(next) else { return nil }
        return TaskPostponement(originals: originals, revisions: revisions)
    }

    @discardableResult
    func undoPostponement(_ undo: TaskPostponement) -> Bool {
        var next = document
        var restored = 0
        for index in next.records.indices {
            let task = next.records[index]
            guard undo.revisions[task.id] == task.updatedAt,
                  let original = undo.originals[task.id], task.kind == .task,
                  !task.completed, task.archivedTaskStatus == nil else { continue }
            // Keep the current attachment URLs and category assignments after cloud sync.
            next.records[index].text = original.text
            next.records[index].dueDate = original.dueDate
            next.records[index].dueDateIsManual = original.dueDateIsManual
            next.records[index].manualPrecision = original.manualPrecision
            next.records[index].reminderMinutes = original.reminderMinutes
            next.records[index].taskRecurrenceAnchor = original.taskRecurrenceAnchor
            next.records[index].updatedAt = timestamp(after: task.updatedAt)
            restored += 1
        }
        guard restored == undo.count else {
            errorMessage = "任务已更新，已保留最新内容，未撤销改期。"
            return false
        }
        return commit(next)
    }

    func toggleCompleted(_ id: UUID, now: Date = Date(), offerUndo: Bool = false) {
        guard let index = document.records.firstIndex(where: { $0.id == id }) else { return }
        let task = document.records[index]
        guard task.kind == .task, task.archivedTaskStatus == nil else { return }
        if task.completed {
            _ = reopenTask(at: index, removingSuccessor: task.recurringTaskSuccessorID, requireUntouched: false)
            return
        }
        guard let action = completeTask(at: index, now: now), offerUndo else { return }
        completionHistory.append(action)
        offerLatestCompletion()
    }

    // A round owns its undo tokens independently of the short-lived list toast.
    // Never toggle an already completed or changed task after an interactive drag.
    func completeForReview(_ id: UUID, revision: Date) -> CompletionAction? {
        guard let index = document.records.firstIndex(where: { $0.id == id }) else { return nil }
        let record = document.records[index]
        guard record.updatedAt == revision, record.kind == .task,
              record.archivedTaskStatus == nil, !record.completed else { return nil }
        return completeTask(at: index, now: Date())
    }

    func undoReviewedCompletion(_ action: CompletionAction) -> Bool {
        guard canOfferCompletionUndo(action),
              let index = document.records.firstIndex(where: { $0.id == action.notice.taskID }) else { return false }
        return reopenTask(at: index, removingSuccessor: action.notice.successorID, requireUntouched: true)
    }

    private func completeTask(at index: Int, now: Date) -> CompletionAction? {
        let task = document.records[index]
        var next = document
        let stamp = timestamp(after: task.updatedAt)
        next.records[index].completed = true
        next.records[index].taskCompletedAt = now
        next.records[index].updatedAt = stamp
        let successor = recurringSuccessor(of: task, completed: now, stamp: stamp)
        if let successor {
            next.records[index].recurringTaskSuccessorID = successor.id
            next.records.append(successor)
        }
        guard commit(next) else { return nil }
        let notice = TaskCompletionUndo(taskID: task.id, completedAt: now, offeredAt: Date(), successorID: successor?.id)
        return CompletionAction(notice: notice, revision: stamp)
    }

    private func offerLatestCompletion() {
        completionUndoTimeout?.cancel()
        completionUndoTimeout = nil
        expiredCompletionAction = nil
        undoCompletion = completionHistory.last?.notice
        guard let notice = undoCompletion else { return }
        completionUndoTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self, self.undoCompletion == notice else { return }
            self.expiredCompletionAction = self.completionHistory.last
            self.completionHistory.removeAll()
            self.completionUndoTimeout = nil
            self.undoCompletion = nil
        }
    }

    @discardableResult
    func undoTaskCompletion(_ notice: TaskCompletionUndo) -> Bool {
        guard let action = completionHistory.last ?? expiredCompletionAction, action.notice == notice,
              let index = document.records.firstIndex(where: { isCompletion($0, matching: notice) }) else { return false }
        guard document.records[index].updatedAt == action.revision,
              (latestUndoDate ?? .distantPast) <= notice.offeredAt else {
            errorMessage = "任务已发生变化，已保留最新内容。"
            return false
        }
        guard reopenTask(at: index, removingSuccessor: notice.successorID, requireUntouched: true) else { return false }
        expiredCompletionAction = nil
        return true
    }

    private func isCompletion(_ task: Capture, matching notice: TaskCompletionUndo) -> Bool {
        task.id == notice.taskID && task.kind == .task && task.archivedTaskStatus == nil &&
            task.completed && task.taskCompletedAt == notice.completedAt
    }

    // Revalidate only the top. A successful undo, manual uncheck or sync can
    // expose an older entry. Give that entry a full window, but keep its
    // original place relative to deletions and other kinds of undo.
    private func reconcileCompletionUndo() {
        while let action = completionHistory.last, !canOfferCompletionUndo(action) {
            completionHistory.removeLast()
        }
        if undoCompletion != completionHistory.last?.notice { offerLatestCompletion() }
    }

    private func canOfferCompletionUndo(_ action: CompletionAction) -> Bool {
        guard let task = document.records.first(where: { $0.id == action.notice.taskID }),
              task.updatedAt == action.revision, isCompletion(task, matching: action.notice) else { return false }
        guard let id = action.notice.successorID,
              let successor = document.records.first(where: { $0.id == id }) else { return true }
        return isUntouchedSuccessor(successor)
    }

    private func isUntouchedSuccessor(_ successor: Capture) -> Bool {
        successor.kind == .task && !successor.completed && successor.updatedAt == successor.createdAt &&
            recurringTaskTopic?(successor) == successor.inheritedTaskTopicID
    }

    private func reopenTask(at index: Int, removingSuccessor successorID: UUID?, requireUntouched: Bool) -> Bool {
        let task = document.records[index]
        var next = document
        next.records[index].completed = false
        next.records[index].taskCompletedAt = nil
        next.records[index].updatedAt = timestamp(after: task.updatedAt)
        if let successorID, task.recurringTaskSuccessorID == successorID {
            if let successor = next.records.first(where: { $0.id == successorID }) {
                if isUntouchedSuccessor(successor) {
                    next.records[index].recurringTaskSuccessorID = nil
                    next.records.removeAll { $0.id == successorID }
                    next.deletions.append(.init(id: successorID, updatedAt: timestamp(after: successor.updatedAt)))
                } else if requireUntouched {
                    errorMessage = "下一次任务已修改，无法撤销本次完成。"
                    return false
                }
            } else if requireUntouched {
                next.records[index].recurringTaskSuccessorID = nil
            }
        }
        return commit(next)
    }

    private func recurringSuccessor(of task: Capture, completed: Date, stamp: Date) -> Capture? {
        guard task.recurringTaskSuccessorID == nil, let rule = task.taskRecurrence,
              let previous = task.workspaceDeadline,
              let next = rule.nextDate(scheduled: previous.date, completed: completed,
                                       anchor: task.taskRecurrenceAnchor ?? previous.date) else { return nil }
        let nextDay = previous.precision.date(on: next, clock: previous.date)
        return Capture(
            id: UUID(), text: task.taskDisplayTitle, kind: .task, link: task.link,
            createdAt: stamp, dueDate: nextDay, completed: false, updatedAt: stamp,
            attachment: task.attachment, dueDateIsManual: true, manualPrecision: previous.precision,
            reminderMinutes: task.effectiveReminder, taskMarkdown: task.taskMarkdown, taskRecurrence: rule,
            taskRecurrenceAnchor: task.taskRecurrenceAnchor ?? previous.date,
            inheritedTaskTopicID: recurringTaskTopic?(task), origin: .recurrence,
            taskPriority: task.taskPriority, taskTags: task.taskTags
        )
    }

    func saveQuickMemo(_ memo: Capture) -> Bool {
        guard memo.category == .idea, memo.quickMemoText != nil else { return false }
        if let current = records.first(where: { $0.id == memo.id }) {
            guard current.category == .idea else { return false }
            if current.unifiedNoteText == memo.quickMemoText, current.attachment == memo.attachment { return true }
            guard memo.updatedAt > current.updatedAt else { return false }
            return mutate(memo.id) { record in
                record.quickMemoText = memo.quickMemoText
                record.noteTitle = memo.noteTitle
                record.noteMarkdown = memo.noteMarkdown
                record.text = memo.text
                record.link = memo.link
                record.attachment = memo.attachment
            }
        }
        return importRecords([memo]) == 1
    }

    #if os(iOS)
    func undoMemoConversion(_ original: Capture, converted: Capture) -> Bool {
        guard document.records.contains(converted) else {
            errorMessage = "归类后的记录已经修改或移除，无法直接撤销。"
            return false
        }
        return mutate(converted.id) { $0 = original }
    }
    #endif

    @discardableResult
    func delete(_ id: UUID) -> Bool {
        deleteRecords([id])
    }

    @discardableResult
    func deleteRecords(_ ids: Set<UUID>, batchID explicitBatchID: UUID? = nil) -> Bool {
        let batchID = explicitBatchID ?? (ids.count > 1 ? UUID() : nil)
        let removedAt = Date()
        let removed = records.filter { ids.contains($0.id) }.map {
            DeletedCapture(record: $0, deletedAt: timestamp(after: $0.updatedAt), batchID: batchID)
        }
        guard let last = removed.last else { return true }
        var next = document
        next.records.removeAll { ids.contains($0.id) }
        let tombstones = removed.map { CaptureDeletion(id: $0.id, updatedAt: $0.deletedAt) }
        next.deletions.append(contentsOf: tombstones)
        next.recentDeletions = (next.recentDeletions ?? []) + removed
        guard commit(next) else { return false }
        attachmentRemovalUndo = nil
        deletionHistory.append(DeletionBatch(tombstones: tombstones, removedAt: removedAt))
        undoTimeout?.cancel()
        let notice = DeleteUndoNotice(deleted: last, ids: Set(removed.map(\.id)), deadline: removedAt.addingTimeInterval(10))
        undoDeletion = notice
        undoTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.dismissUndoNotice(notice)
        }
        return true
    }

    @discardableResult
    func undoDeletionFromMenu(_ notice: DeleteUndoNotice) -> Bool {
        // Never undo a second deletion of the same item via an older menu.
        guard let last = deletionHistory.last, Set(last.tombstones.map(\.id)) == notice.ids,
              last.tombstones.contains(where: { $0.id == notice.deleted.id && $0.updatedAt == notice.deleted.deletedAt }) else {
            return false
        }
        return restoreDeleted(notice.ids)
    }

    @discardableResult
    func undoLastDeletion() -> Bool {
        guard let last = deletionHistory.last else { return false }
        return restoreDeleted(Set(last.tombstones.map(\.id)))
    }

    var latestUndoDate: Date? {
        [attachmentRemovalUndo?.removedAt, deletionHistory.last?.removedAt, undoCompletion?.offeredAt].compactMap { $0 }.max()
    }

    @discardableResult
    func undoLastChange() -> Bool {
        if let notice = undoCompletion, notice.offeredAt == latestUndoDate { return undoTaskCompletion(notice) }
        if let undo = attachmentRemovalUndo { return undoAttachmentRemoval(in: undo.recordID) }
        return undoLastDeletion()
    }

    @discardableResult
    func undoAttachmentRemoval(in id: UUID) -> Bool {
        guard let undo = attachmentRemovalUndo, undo.recordID == id else { return false }
        return mutate(id) { $0.attachment = undo.previousAttachment }
    }

    func dismissUndoNotice(_ notice: DeleteUndoNotice) {
        guard notice == undoDeletion else { return }
        undoTimeout?.cancel()
        undoTimeout = nil
        undoDeletion = nil
    }

    @discardableResult
    func restoreDeleted(_ id: UUID) -> Bool {
        restoreDeleted([id])
    }

    @discardableResult
    func restoreDeleted(_ ids: Set<UUID>) -> Bool {
        guard !ids.isEmpty else { return false }
        let available = recentlyDeleted.filter { ids.contains($0.id) && $0.isRecoverable }
        let tombstones = Set(document.deletions.map(\.identity))
        let active = Set(records.map(\.id))
        guard available.count == ids.count, active.isDisjoint(with: ids), available.allSatisfy({
            tombstones.contains(CaptureDeletion(id: $0.id, updatedAt: $0.deletedAt))
        }) else {
            errorMessage = "部分记录已恢复或超出保留期，请重新选择。"
            return false
        }
        var next = document
        next.deletions.removeAll { ids.contains($0.id) }
        next.recentDeletions?.removeAll { ids.contains($0.id) }
        next.records.append(contentsOf: available.map { deleted in
            var record = deleted.record
            record.updatedAt = timestamp(after: deleted.deletedAt)
            return record
        })
        return commit(next)
    }

    func purgeDeleted(_ expected: Set<CaptureDeletion>) -> Bool {
        guard !expected.isEmpty else { return false }
        let snapshots = (document.recentDeletions ?? []).filter {
            expected.contains(.init(id: $0.id, updatedAt: $0.deletedAt))
        }
        let ids = Set(snapshots.map(\.id))
        guard snapshots.count == expected.count, expected.isSubset(of: Set(document.deletions.map(\.identity))),
              records.allSatisfy({ !ids.contains($0.id) }) else {
            errorMessage = "最近删除中的记录已变化，请重新选择。"
            return false
        }
        var next = document
        next.recentDeletions?.removeAll { ids.contains($0.id) }
        // Keep the deletion markers so sync or a later import cannot revive a purged record.
        return commit(next, requestSync: false, purgedSnapshots: snapshots)
    }

    var nextTrashExpiration: Date? { document.recentDeletions?.map(\.expiresAt).min() }

    var folderSyncDocument: CaptureDocument? {
        guard canWrite else { return nil }
        return CaptureDocument(records: document.records, deletions: document.deletions)
    }

    func applyFolderSync(_ incoming: CaptureDocument, since base: CaptureDocument? = nil) throws -> Bool {
        guard let current = folderSyncDocument else { return false }
        if incoming.records == current.records, incoming.deletions == current.deletions { return true }
        let byID = Dictionary(current.records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Records in the local store can be in a different order. Avoid hashing entire
        // bodies and attachments on the main thread just to compare two snapshots.
        func sameRecords(_ candidates: [Capture]) -> Bool {
            candidates.count == byID.count && byID.count == current.records.count &&
                candidates.allSatisfy { byID[$0.id] == $0 }
        }
        if base != nil, incoming.deletions == current.deletions, sameRecords(incoming.records) { return true }
        // Keep newer local edits made while the sync files were being read.
        let receivedDates = Dictionary(incoming.records.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: max)
        let newer = CaptureDocument(
            records: current.records.filter { receivedDates[$0.id] != $0.updatedAt },
            deletions: current.deletions
        )
        // The same content timestamp can have a newer local filing decision from a swipe during sync.
        // Keep the incoming file paths, which the folder exchange has resolved for this device.
        var incoming = incoming
        for index in incoming.records.indices {
            let record = incoming.records[index]
            guard let original = byID[record.id] else { continue }
            if record.origin == nil, let origin = original.origin { incoming.records[index].origin = origin }
            if let assignment = original.topicAssignment, assignment.category.unified == record.category,
               assignment.supersedes(record.topicAssignment) {
                incoming.records[index].topicAssignment = assignment
            }
        }
        var next = try CaptureDocument.integrating(newer, with: incoming, since: base)
        // A pure edit cannot change local recovery snapshots. Do not rebuild
        // two sets of the entire deletion history in that case.
        if next.deletions == current.deletions {
            if sameRecords(next.records) { return true }
            next.recentDeletions = document.recentDeletions
            return commit(next, requestSync: false)
        }
        let prior = Set(current.deletions.map(\.identity))
        let latest = Set(next.deletions.map(\.identity))
        let kept = (document.recentDeletions ?? []).filter {
            latest.contains(CaptureDeletion(id: $0.id, updatedAt: $0.deletedAt))
        }
        let received = latest.subtracting(prior).compactMap { deletion in
            byID[deletion.id].map { DeletedCapture(record: $0, deletedAt: deletion.updatedAt) }
        }
        let snapshots = kept + received
        next.recentDeletions = snapshots.isEmpty ? nil : snapshots
        guard Set(next.deletions) != Set(current.deletions) || snapshots != (document.recentDeletions ?? []) || !sameRecords(next.records) else { return true }
        return commit(next, requestSync: false)
    }

    func scheduleConflict() {
        errorMessage = "任务已在别处更改，请重新打开日期面板。"
    }

    func clearError() {
        errorMessage = nil
    }

    @discardableResult
    private func mutate(_ id: UUID, changes: (inout Capture) -> Void) -> Bool {
        guard let index = document.records.firstIndex(where: { $0.id == id }) else { return false }
        var next = document
        let previous = next.records[index]
        changes(&next.records[index])
        guard previous != next.records[index] else { return true }
        next.records[index].updatedAt = timestamp(after: previous.updatedAt)
        return commit(next)
    }

    private func timestamp(after prior: Date) -> Date {
        max(Date(), prior.addingTimeInterval(0.001))
    }

    #if os(macOS)
    func saveAutomaticTranscript(_ text: String, recordings: [URL], for id: UUID) -> Bool {
        let transcript = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let consumed = Set(recordings)
        guard !transcript.isEmpty, !consumed.isEmpty,
              let record = records.first(where: { $0.id == id }),
              case .files(let files) = record.attachment, consumed.isSubset(of: Set(files)) else { return false }
        let remaining = files.filter { !consumed.contains($0) }
        func append(to body: String) -> String {
            let content = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if content.isEmpty { return transcript }
            if content == transcript || content.hasSuffix("\n\n" + transcript) { return body }
            return body + "\n\n" + transcript
        }
        let saved = mutate(id) { capture in
            if record.kind == .task {
                capture.taskMarkdown = append(to: record.taskMarkdown ?? "")
            } else {
                capture.noteTitle = record.noteTitle ?? record.capturedNoteTitle
                    ?? transcript.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) }
                capture.noteMarkdown = append(to: record.noteBody)
                if capture.quickMemoText != nil { capture.quickMemoText = Capture.memoEditorText(title: capture.noteTitle, body: capture.noteBody) }
            }
            capture.attachment = remaining.isEmpty ? nil : .files(remaining)
            if var receipt = capture.feishuMedia {
                for index in receipt.items.indices where receipt.items[index].localURL.map(consumed.contains) == true {
                    receipt.items[index].localURL = nil
                    receipt.items[index].lastError = nil
                    receipt.items[index].transcribed = true
                }
                capture.feishuMedia = receipt
            }
        }
        if saved, record.category == .idea, record.feishuMedia == nil,
           let current = records.first(where: { $0.id == id }), current != record {
            onNewNote?(current, transcript)
        }
        return saved
    }

    func applyIdeaSortAudio(_ changes: [IdeaSortAudioChange], restoring: Bool = false) -> Bool {
        guard !changes.isEmpty else { return true }
        let byID = Dictionary(uniqueKeysWithValues: changes.map { ($0.id, $0) })
        var next = document
        for index in next.records.indices {
            let record = next.records[index]
            guard record.category == .idea, let change = byID[record.id] else { continue }
            let transcriptInNote = change.storesTranscriptInNote == true
            let transcribedText = transcriptInNote ? change.originalText : change.transcript
            let transcribedNote = transcriptInNote ? change.transcript : change.originalNoteMarkdown
            let expectedText = restoring ? transcribedText : change.originalText
            let expectedAttachment = restoring ? change.remainingAttachment : change.originalAttachment
            let expectedNote = restoring ? transcribedNote : change.originalNoteMarkdown
            let newText = restoring ? change.originalText : transcribedText
            let newAttachment = restoring ? change.originalAttachment : change.remainingAttachment
            let newNote = restoring ? change.originalNoteMarkdown : transcribedNote
            if record.text == newText, record.attachment == newAttachment, record.noteMarkdown == newNote { continue }
            guard record.text == expectedText, record.attachment == expectedAttachment, record.noteMarkdown == expectedNote else {
                if restoring { continue }
                return false
            }
            next.records[index].text = newText
            next.records[index].attachment = newAttachment
            next.records[index].noteMarkdown = newNote
            next.records[index].updatedAt = timestamp(after: record.updatedAt)
        }
        return next == document || commit(next)
    }
    #endif

    private func load() {
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            if let current = try? decoder.decode(CaptureDocument.self, from: data) {
                document = current
            } else {
                document.records = try decoder.decode([Capture].self, from: data)
            }
            document.retainCollectionHistory()
            records = sortedRecords(document.records)
            recentlyDeleted = sortedDeletions(document)
            canWrite = true
            removeExpiredSnapshotsIfNeeded()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            canWrite = true
        } catch {
            errorMessage = "读取本地收件箱失败。原有文件仍保留在设备上。"
        }
    }

    @discardableResult
    private func commit(_ next: CaptureDocument, requestSync: Bool = true, purgedSnapshots: [DeletedCapture] = []) -> Bool {
        guard canWrite else {
            errorMessage = "收件箱读取失败，请重新打开应用后再试。"
            return false
        }

        var next = next
        next.retainCollectionHistory()
        let now = Date()
        let expired = (next.recentDeletions ?? []).filter { $0.expiresAt <= now }
        let retained = (next.recentDeletions ?? []).filter { $0.expiresAt > now }
        next.recentDeletions = retained.isEmpty ? nil : retained
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try filePages.write(next, replacing: document, to: fileURL)
            let trashChanged = document.recentDeletions != next.recentDeletions
            document = next
            records = sortedRecords(next.records)
            if trashChanged {
                recentlyDeleted = sortedDeletions(next)
                let recoverable = Set(recentlyDeleted.map { CaptureDeletion(id: $0.id, updatedAt: $0.deletedAt) })
                for index in deletionHistory.indices {
                    deletionHistory[index].tombstones.removeAll { !recoverable.contains($0) }
                }
                deletionHistory.removeAll { $0.tombstones.isEmpty }
                if let undoDeletion, !undoDeletion.ids.isSubset(of: Set(recentlyDeleted.map(\.id))) {
                    dismissUndoNotice(undoDeletion)
                }
            }
            if let undo = attachmentRemovalUndo,
               !next.records.contains(where: { $0.id == undo.recordID && $0.attachment == undo.remainingAttachment }) {
                attachmentRemovalUndo = nil
            }
            reconcileCompletionUndo()
            if errorMessage != nil { errorMessage = nil }
            if !removeUnreferencedTrashFiles(in: purgedSnapshots + expired, keeping: next) {
                errorMessage = "记录已彻底删除，但部分本地附件未能清理。"
            }
            if requestSync { onLocalSyncChange?() }
            return true
        } catch {
            errorMessage = "这次更改未保存到设备，请稍后再试。"
            return false
        }
    }

    private func sortedDeletions(_ data: CaptureDocument) -> [DeletedCapture] {
        (data.recentDeletions ?? []).filter(\.isRecoverable).sorted { $0.deletedAt > $1.deletedAt }
    }

    func removeExpiredSnapshotsIfNeeded() {
        if document.recentDeletions?.contains(where: { !$0.isRecoverable }) == true {
            commit(document, requestSync: false)
        }
    }

    private func removeUnreferencedTrashFiles(in snapshots: [DeletedCapture], keeping next: CaptureDocument) -> Bool {
        guard !snapshots.isEmpty else { return true }
        func files(of attachment: CaptureAttachment?) -> [URL] {
            if case .files(let urls) = attachment { return urls }
            return []
        }
        func files(of record: Capture) -> [URL] {
            files(of: record.attachment) + (record.feishuMedia?.items.compactMap(\.localURL) ?? [])
        }
        func localPaths(_ urls: [URL]) -> Set<URL> {
            Set(urls.filter(\.isFileURL).map { $0.resolvingSymlinksInPath().standardizedFileURL })
        }
        let candidates = localPaths(snapshots.flatMap { files(of: $0.record) })
        guard !candidates.isEmpty else { return true }
        let referenced = localPaths(next.records.flatMap { files(of: $0) } +
                                    (next.recentDeletions ?? []).flatMap { files(of: $0.record) } +
                                    files(of: attachmentRemovalUndo?.previousAttachment))
        let home = localDirectory.resolvingSymlinksInPath().standardizedFileURL
        let managedPrefixes = ["Attachments", "Imports/Feishu", "Imports/Flomo"].map { home.path + "/" + $0 + "/" }
        let manager = FileManager.default
        var removedAll = true
        for url in candidates.subtracting(referenced) where managedPrefixes.contains(where: { url.path.hasPrefix($0) }) {
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey])
                if values.isRegularFile == true { try manager.removeItem(at: url) }
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                continue
            } catch {
                removedAll = false
            }
        }
        return removedAll
    }

    private func sortedRecords(_ entries: [Capture]) -> [Capture] {
        func isEarlier(_ lhs: Capture, _ rhs: Capture) -> Bool {
            if lhs.createdAt == rhs.createdAt {
                return lhs.id.uuidString < rhs.id.uuidString
            }
            return lhs.createdAt > rhs.createdAt
        }
        // Keep sharing the document's array when it is already in display order.
        for i in entries.indices.dropFirst() where isEarlier(entries[i], entries[i - 1]) {
            return entries.sorted(by: isEarlier)
        }
        return entries
    }
}

extension Capture {
    // Excerpts can be identical even when full notes or their attachments differ.
    func sameFilingContent(as other: Capture) -> Bool {
        guard category == other.category, attachment == nil, other.attachment == nil,
              feishuMedia == nil, other.feishuMedia == nil, link == other.link else { return false }
        return text == other.text && noteTitle == other.noteTitle && noteMarkdown == other.noteMarkdown &&
            quickMemoText == other.quickMemoText && collectionNote == other.collectionNote && taskMarkdown == other.taskMarkdown &&
            taskPriority == other.taskPriority && taskTags == other.taskTags
    }
}

// A preview is read-only. A confirmed batch and its inverse each write one document.
// Undo is local to the device that performed the action, like the other inbox receipts.
enum FilingDecision: Hashable {
    case topic(String), task
    // Only an explicit user action can mark a row for deletion. When the
    // preview identifies a true duplicate, its counterpart must also survive.
    case trash(keeping: UUID?)
}

/// The model can point at an existing phrase. Task text and dates are derived locally.
struct FilingTask: Hashable, Identifiable, Sendable {
    let id: UUID
    let source: UUID
    let phrase: String
    let title: String
    let due: Date?
    let precision: CaptureDeadlinePrecision?

    init(phrase: String, from record: Capture) {
        source = record.id
        self.phrase = phrase
        let match = CaptureClassifier.detectedDeadline(in: phrase, capturedAt: record.createdAt)
        due = match?.date
        precision = match?.precision
        title = Capture(id: record.id, text: phrase, kind: .task, createdAt: record.createdAt,
                        dueDate: match?.date, completed: false, updatedAt: record.updatedAt).taskDisplayTitle
        let key = "filing/\(source.uuidString)/" + phrase.lowercased().filter { !$0.isWhitespace }
        id = Self.identity(key)
    }

    // Independent previews on two devices identify the same task. After an undo,
    // retain the tombstone and use the same successor identity on both devices.
    private static func identity(_ key: String) -> UUID {
        SHA256.hash(data: Data(key.utf8)).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    func nextID(deleted: (UUID) -> Bool) -> UUID {
        var candidate = id
        while deleted(candidate) { candidate = Self.identity("filing/redo/" + candidate.uuidString) }
        return candidate
    }
}

/// A date proposal is grounded in the original text. Only suggest missing dates,
/// never override a user's explicit “无日期” or an existing recurring schedule.
struct FilingDate: Equatable, Sendable {
    let date: Date
    let precision: CaptureDeadlinePrecision

    init?(_ record: Capture) {
        guard record.category == .task, !record.completed, record.archivedTaskStatus == nil,
              record.dueDate == nil, record.dueDateIsManual != true, record.taskRecurrence == nil else { return nil }
        let title = record.hasGeneratedAttachmentTitle ? "" : record.text
        let text = [title, String((record.taskMarkdown ?? "").prefix(800))].joined(separator: "\n")
        guard let match = CaptureClassifier.detectedDeadline(in: text, capturedAt: record.createdAt),
              match.recurrence(in: text) == nil else { return nil }
        date = match.date
        precision = match.precision
    }
}

struct FilingReceipt {
    let id = UUID()
    let category: CaptureCategory
    let assignments: [UUID: CaptureTopicAssignment]
    let conversions: [UUID: Capture]
    let stamps: [UUID: Date]
    let extracted: [Capture]
    var count: Int { Set(assignments.keys).union(stamps.keys).count + extracted.count }
}

extension CaptureStore {
    @discardableResult
    func filePreview(_ decisions: [UUID: FilingDecision], category: CaptureCategory,
                     preview: [UUID: Capture], catalog: CaptureBrowseCatalog, tasks: [FilingTask] = [],
                     dates: [UUID: FilingDate] = [:], saveTopics: () throws -> Void = {}) -> Bool {
        guard CaptureCategory.filingDestinations.contains(category), !decisions.isEmpty || !tasks.isEmpty || !dates.isEmpty,
              dates.isEmpty || category == .task else { return false }
        if category == .task, !tasks.isEmpty || decisions.values.contains(.task) { return false }
        let indexes = Dictionary(uniqueKeysWithValues: document.records.indices.map { (document.records[$0].id, $0) })
        func unchanged(_ id: UUID) -> Bool {
            guard let index = indexes[id], let original = preview[id] else { return false }
            let current = document.records[index]
            return current.category == category && current.updatedAt == original.updatedAt &&
                current.topicAssignment == original.topicAssignment && catalog.topicID(for: current) == nil
        }
        var next = document
        var assignments: [UUID: CaptureTopicAssignment] = [:]
        var conversions: [UUID: Capture] = [:]
        var stamps: [UUID: Date] = [:]
        var removed = Set<UUID>()
        let batch = UUID()
        var extracted = [Capture]()
        var inserted = Set<UUID>()
        for task in tasks {
            let id = task.nextID(deleted: wasDeleted)
            guard unchanged(task.source),
                  decisions[task.source].map({ if case .topic = $0 { return true }; return false }) ?? true,
                  indexes[id] == nil, inserted.insert(id).inserted else {
                errorMessage = "原记录已变化或任务已提取。整批未执行，请重新预览。"
                return false
            }
            let now = Date()
            extracted.append(Capture(id: id, text: task.title, kind: .task, createdAt: now,
                                     dueDate: task.due, completed: false, updatedAt: now,
                                     dueDateIsManual: true, manualPrecision: task.precision,
                                     originalTaskInput: task.phrase, origin: .assistant))
        }
        for (id, decision) in decisions {
            guard unchanged(id), let index = indexes[id] else {
                errorMessage = "记录已修改、归类或移除。整批未执行，请重新预览。"
                return false
            }
            let original = document.records[index]
            switch decision {
            case .topic(let topic):
                guard catalog.containsTopic(topic, in: category) else {
                    errorMessage = "目标分类已变化。整批未执行，请重新预览。"
                    return false
                }
                let previous = max(original.topicAssignment?.changedAt ?? .distantPast,
                                   catalog.membershipDates?[category.rawValue]?[id.uuidString] ?? .distantPast)
                let assignment = CaptureTopicAssignment(category: category, topicID: topic, changedAt: timestamp(after: previous))
                next.records[index].topicAssignment = assignment
                assignments[id] = assignment
            case .task:
                conversions[id] = original
                next.records[index].changeCategory(to: .task)
                let stamp = timestamp(after: original.updatedAt)
                next.records[index].updatedAt = stamp
                next.records[index].topicAssignment = .init(category: .task, topicID: nil, changedAt: stamp)
                next.records[index].dueDateIsManual = true
                stamps[id] = stamp
            case .trash(let keep):
                guard original == preview[id], dates[id] == nil else {
                    errorMessage = "待删除记录已变化或同时设置了日期。整批未执行，请重新预览。"
                    return false
                }
                if let keep {
                    guard category != .task, id != keep, unchanged(keep), let other = indexes[keep],
                          original.sameFilingContent(as: document.records[other]),
                          decisions[keep].map({ if case .trash = $0 { return false }; return true }) ?? true else {
                        errorMessage = "请保留至少一条原记录。若对照记录已变化，请重新预览。"
                        return false
                    }
                }
                let stamp = timestamp(after: original.updatedAt)
                removed.insert(id)
                stamps[id] = stamp
                next.deletions.append(.init(id: id, updatedAt: stamp))
                if next.recentDeletions == nil { next.recentDeletions = [] }
                next.recentDeletions?.append(.init(record: original, deletedAt: stamp, batchID: batch))
            }
        }
        for (id, proposed) in dates {
            guard unchanged(id), let index = indexes[id], FilingDate(document.records[index]) == proposed else {
                errorMessage = "任务或日期已变化。整批未执行，请重新预览。"
                return false
            }
            let original = document.records[index]
            conversions[id] = original
            let stamp = timestamp(after: original.updatedAt)
            next.records[index].applyWorkspaceSchedule(proposed.date, recurrence: nil, precision: proposed.precision)
            next.records[index].updatedAt = stamp
            stamps[id] = stamp
        }
        next.records.removeAll { removed.contains($0.id) }
        next.records.append(contentsOf: extracted)
        // A stale preview must not create empty topics. Finish every record,
        // date and task check before persisting a board's new destinations.
        guard canWrite else { return false }
        do { try saveTopics() }
        catch {
            errorMessage = "无法保存新分类，未执行本次整理。请稍后重试。"
            return false
        }
        guard commit(next) else { return false }
        filingReceipts[category] = FilingReceipt(category: category, assignments: assignments, conversions: conversions, stamps: stamps,
                                                extracted: extracted)
        return true
    }

    @discardableResult
    func undoFiling(_ receipt: FilingReceipt, catalog: CaptureBrowseCatalog) -> Bool {
        guard filingReceipts[receipt.category]?.id == receipt.id else { return false }
        var next = document
        let indexes = Dictionary(uniqueKeysWithValues: next.records.indices.map { (next.records[$0].id, $0) })
        func conflict() -> Bool {
            errorMessage = "这批记录中有内容已被再次处理，未覆盖后续修改。"
            return false
        }
        for (id, assignment) in receipt.assignments {
            guard let index = indexes[id], next.records[index].category == receipt.category,
                  next.records[index].topicAssignment == assignment,
                  catalog.topicID(for: next.records[index]) == assignment.topicID,
                  (catalog.membershipDates?[receipt.category.rawValue]?[id.uuidString] ?? .distantPast) <= assignment.changedAt else { return conflict() }
            next.records[index].topicAssignment = .init(category: receipt.category, topicID: nil, changedAt: timestamp(after: assignment.changedAt))
        }
        var restored = Set<UUID>()
        for (id, stamp) in receipt.stamps {
            if var original = receipt.conversions[id] {
                guard let index = indexes[id], next.records[index].category == .task,
                      next.records[index].updatedAt == stamp, catalog.topicID(for: next.records[index]) == nil,
                      receipt.assignments[id] != nil || catalog.topicID(for: original) == nil else { return conflict() }
                // Keep the newer “unfiled” stamp when undoing both a folder and a date.
                if receipt.assignments[id] != nil { original.topicAssignment = next.records[index].topicAssignment }
                original.updatedAt = timestamp(after: stamp)
                original.attachment = next.records[index].attachment
                original.feishuMedia = next.records[index].feishuMedia
                next.records[index] = original
            } else {
                guard indexes[id] == nil,
                      let deleted = next.recentDeletions?.first(where: { $0.id == id && $0.deletedAt == stamp && $0.isRecoverable }),
                      next.deletions.contains(where: { $0.id == id && $0.updatedAt == stamp }) else { return conflict() }
                var original = deleted.record
                original.updatedAt = timestamp(after: stamp)
                next.records.append(original)
                restored.insert(id)
            }
        }
        if !receipt.extracted.isEmpty {
            let ids = Set(receipt.extracted.map(\.id))
            for task in receipt.extracted {
                guard let index = indexes[task.id], next.records[index] == task, catalog.topicID(for: task) == nil else {
                    return conflict()
                }
                next.deletions.append(.init(id: task.id, updatedAt: timestamp(after: task.updatedAt)))
            }
            next.records.removeAll { ids.contains($0.id) }
        }
        next.deletions.removeAll { restored.contains($0.id) }
        next.recentDeletions?.removeAll { restored.contains($0.id) }
        guard commit(next) else { return false }
        filingReceipts[receipt.category] = nil
        return true
    }
}

/// Three-way edits use the version the user actually opened. Never inject conflict
/// markers into Markdown, where they would become part of the rendered document.
enum CaptureEdits {
    private struct Change: Equatable {
        let range: Range<Int>
        let replacement: [String]
    }

    private static func changes(from old: [String], to new: [String]) -> [Change] {
        let difference = new.difference(from: old)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let j, _, _): inserted.insert(j)
            }
        }
        var result: [Change] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            let start = i, offset = j
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            if start == i && offset == j {
                i += 1
                j += 1
            } else {
                result.append(Change(range: start..<i, replacement: Array(new[offset..<j])))
            }
        }
        return result
    }

    static func text(base: String, local: String, remote: String) -> String? {
        if local == base || local == remote { return remote }
        if remote == base { return local }
        // Bound the worst case for a large paste on the editor's main thread.
        let documents = [base, local, remote]
        guard documents.allSatisfy({ $0.utf8.count <= 256_000 }) else { return nil }
        let lines = documents.map { $0.components(separatedBy: "\n") }
        guard lines.allSatisfy({ $0.count <= 1500 }) else { return nil }
        var edits = changes(from: lines[0], to: lines[2])
        for edit in changes(from: lines[0], to: lines[1]) {
            if edits.contains(edit) { continue }
            if let index = edits.firstIndex(where: { $0.range == edit.range && edit.range.isEmpty }) {
                // Both appended lines at the end. Preserve their order within each branch.
                guard edit.range.lowerBound == lines[0].count else { return nil }
                let other = edits[index].replacement
                if other.starts(with: edit.replacement) { continue }
                edits[index] = Change(range: edit.range, replacement: edit.replacement.starts(with: other)
                    ? edit.replacement : other + edit.replacement)
            } else {
                edits.append(edit)
            }
        }
        edits.sort { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }
        var result: [String] = []
        var cursor = 0
        for edit in edits {
            guard edit.range.lowerBound >= cursor else { return nil }
            result += lines[0][cursor..<edit.range.lowerBound]
            result += edit.replacement
            cursor = edit.range.upperBound
        }
        result += lines[0][cursor...]
        return result.joined(separator: "\n")
    }

    enum Conflict: Error { case overlappingEdits }

    static func files(base: CaptureAttachment?, local: CaptureAttachment?, remote: CaptureAttachment?) throws -> CaptureAttachment? {
        if local == base || local == remote { return remote }
        if remote == base { return local }
        guard case .files(let lhs) = local, case .files(let rhs) = remote else { throw Conflict.overlappingEdits }
        var original: [URL] = []
        if let base {
            guard case .files(let urls) = base else { throw Conflict.overlappingEdits }
            original = urls
        }
        guard lhs.starts(with: original), rhs.starts(with: original) else { throw Conflict.overlappingEdits }
        var seen = Set(rhs)
        return .files(rhs + lhs.dropFirst(original.count).filter { seen.insert($0).inserted })
    }

    static func combine(base: Capture, local: Capture, remote: Capture) -> Capture? {
        guard base.id == local.id, base.id == remote.id else { return nil }
        if local == base || local == remote { return remote }
        if remote == base { return local }
        guard local.category == base.category, remote.category == base.category else { return nil }
        var result = remote
        var conflict = false
        func apply<T: Equatable>(_ key: WritableKeyPath<Capture, T>) {
            let before = base[keyPath: key], value = local[keyPath: key]
            guard value != before, value != remote[keyPath: key] else { return }
            if remote[keyPath: key] != before { conflict = true }
            result[keyPath: key] = value
        }
        func body(_ key: WritableKeyPath<Capture, String?>) {
            let before = base[keyPath: key], lhs = local[keyPath: key], rhs = remote[keyPath: key]
            guard lhs != before, lhs != rhs else { return }
            if rhs == before { result[keyPath: key] = lhs; return }
            guard let merged = text(base: before ?? "", local: lhs ?? "", remote: rhs ?? "") else {
                conflict = true
                return
            }
            result[keyPath: key] = merged
        }
        do { result.attachment = try files(base: base.attachment, local: local.attachment, remote: remote.attachment) }
        catch { return nil }
        if base.category == .idea && (local.quickMemoText != nil || remote.quickMemoText != nil) {
            // A detail pane can edit the split fields before CaptureStore has
            // mirrored them back into quickMemoText.
            let splitChanged = local.quickMemoText == base.quickMemoText &&
                (local.noteTitle != base.noteTitle || local.noteBody != base.noteBody)
            let edited = splitChanged ? Capture.memoEditorText(title: local.noteTitle, body: local.noteBody) : local.unifiedNoteText
            guard let source = text(base: base.unifiedNoteText, local: edited,
                                    remote: remote.unifiedNoteText) else { return nil }
            if source != remote.unifiedNoteText {
                let split = CaptureMarkdown.titleAndBody(source)
                let plain = source.trimmingCharacters(in: .whitespacesAndNewlines)
                result.text = split?.title ?? (plain.isEmpty ? result.attachment?.title ?? "新笔记" : plain)
                result.noteTitle = result.text
                result.noteMarkdown = split?.markdown ?? ""
                result.quickMemoText = source
                result.link = CaptureClassifier.foundLink(in: source)
            }
        } else {
            apply(\.text)
            apply(\.link)
            apply(\.noteTitle)
            body(\.taskMarkdown)
            body(\.noteMarkdown)
            body(\.collectionNote)
        }
        apply(\.kind)
        apply(\.feishuMedia)
        apply(\.originalTaskInput)
        apply(\.taskPriority)
        apply(\.taskTags)
        apply(\.completed)
        apply(\.taskCompletedAt)
        apply(\.recurringTaskSuccessorID)
        apply(\.archivedTaskStatus)
        apply(\.inheritedTaskTopicID)
        if TaskSchedule(local) != TaskSchedule(base), TaskSchedule(remote) != TaskSchedule(base),
           TaskSchedule(local) != TaskSchedule(remote) { return nil }
        apply(\.dueDate)
        apply(\.dueDateIsManual)
        apply(\.manualPrecision)
        apply(\.reminderMinutes)
        apply(\.taskRecurrence)
        apply(\.taskRecurrenceAnchor)
        return conflict ? nil : result
    }

    static func copy(of record: Capture, id: UUID = UUID(), date: Date = Date()) -> Capture {
        let source = record.category == .idea ? record.unifiedNoteText :
            Capture.memoEditorText(title: record.kind == .task ? record.text : record.noteTitle ?? record.capturedNoteTitle,
                                   body: record.kind == .task ? record.taskMarkdown ?? "" : record.noteBody)
        let label = (record.kind == .task ? record.taskDisplayTitle : record.noteTitle ?? record.capturedNoteTitle ?? "未命名")
        let firstLine = String(label.prefix(while: { !$0.isNewline }).prefix(80))
        let titleLine = firstLine + "（编辑副本）"
        var lines = [titleLine]
        if record.category != .idea, !firstLine.isEmpty, source.hasPrefix(firstLine + "\n") {
            lines.append(String(source.dropFirst(firstLine.count + 1)))
        } else if source != firstLine {
            lines.append(source)
        }
        if let url = record.link?.absoluteString, !source.contains(url) { lines.append(url) }
        let title = lines[0]
        return Capture(id: id, text: title, kind: .inbox, link: record.link, createdAt: date,
                       dueDate: nil, completed: false, updatedAt: date, attachment: record.attachment,
                       noteTitle: title, noteMarkdown: lines.dropFirst().joined(separator: "\n"),
                       quickMemoText: lines.joined(separator: "\n"))
    }
}

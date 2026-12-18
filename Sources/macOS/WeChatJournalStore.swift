import Combine
import Foundation

struct WeChatJournalEntry: Codable, Identifiable, Equatable {
    let day: String
    let text: String
    let updatedAt: Date
    var contexts: [String: String]? = nil
    var groupFlags: [String: Bool]? = nil
    // Old text archives are still readable; newly generated entries also
    // carry their original identities through save, restart and sync.
    var events: [JournalItem]? = nil
    var items: [JournalItem] {
        events ?? JournalInput.wechat(text, contexts: contexts ?? [:], groupFlags: groupFlags ?? [:])
    }
    var id: String { day }
}

@MainActor
final class WeChatJournalStore: ObservableObject {
    static let shared = WeChatJournalStore(documents: .shared,
                                           readArchive: WorkspaceConfiguration.current.localJournalSourcesEnabled)
    @Published private(set) var entries: [WeChatJournalEntry] = []
    @Published private(set) var isWorking = false
    @Published private(set) var status = ""
    @Published private(set) var statusDay: String?
    @Published private(set) var lastSourceDate: Date?

    private struct Page: Codable {
        let entry: WeChatJournalEntry
        let processed: Set<String>
        let latest: Date?
        var localOnly: Bool? = nil
    }

    private let directory: URL
    let documents: JournalDocumentStore?
    private let loadDay: (Date) async throws -> WeChatJournalSourceDay
    private let writeEvents: ([JournalEvent]) async throws -> [JournalItem]
    nonisolated static let timeZone = DiaryBrowser.calendar.timeZone

    static func dayKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    init(directory: URL? = nil, documents: JournalDocumentStore? = nil, readArchive: Bool = true,
         loadDay: @escaping (Date) async throws -> WeChatJournalSourceDay = { try await WeChatJournalSource.load(day: $0) },
         writeEvents: @escaping ([JournalEvent]) async throws -> [JournalItem] = { try await JournalEventWriter.write($0, purpose: .journal) }) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(NevenStorage.folder)/Journals", isDirectory: true)
        self.documents = documents
        self.loadDay = loadDay
        self.writeEvents = writeEvents
        guard readArchive, FileManager.default.fileExists(atPath: self.directory.path) else { return }
        do {
            let files = try FileManager.default.contentsOfDirectory(at: self.directory, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "json" {
                do {
                    let page = try JSONDecoder().decode(Page.self, from: Data(contentsOf: file))
                    guard file.deletingPathExtension().lastPathComponent == page.entry.day else { continue }
                    if !page.entry.text.isEmpty { entries.append(page.entry) }
                    if let latest = page.latest, latest > (lastSourceDate ?? .distantPast) { lastSourceDate = latest }
                } catch { status = "有日记文件读取失败，请检查日记目录。" }
            }
            entries.sort { $0.day > $1.day }
        } catch { status = "日记目录读取失败。\(error.localizedDescription)" }
    }

    @discardableResult
    func generate(for date: Date, now: Date = .now) async -> JournalSourceResult {
        guard !isWorking else { return .needsSource }
        let day = Self.dayKey(for: date)
        statusDay = day
        lastSourceDate = nil
        guard day <= Self.dayKey(for: now) else { status = "请选今天或更早的日期。"; return .needsSource }
        isWorking = true
        defer { isWorking = false }
        status = "正在更新微信来源…"
        let ready = await readAndWrite(date, day: day)
        // The scheduler often runs without a diary window. Publish before acknowledging
        // completion, including after a crash between writing the summary and the timeline.
        if let documents, !Task.isCancelled {
            if let entry = entries.first(where: { $0.day == day }) { documents.importWeChat([entry]) }
            if documents.unsavedDays.contains(day) { documents.save(day) }
            if documents.unsavedDays.contains(day) {
                status = "微信摘要已保留，日记合并未保存。"
                return .needsSave
            }
        }
        return ready
    }

    private func readAndWrite(_ date: Date, day: String) async -> JournalSourceResult {
        var stage: JournalSourceResult = .needsSave
        do {
            let url = directory.appendingPathComponent(day + ".json")
            let previous: Page?
            if FileManager.default.fileExists(atPath: url.path) {
                // Keep a damaged file for recovery. Never silently replace it with a new page.
                previous = try JSONDecoder().decode(Page.self, from: Data(contentsOf: url))
                guard previous?.entry.day == day else { throw IdeaSortFailure("日记文件日期不匹配，请检查文件。") }
            } else { previous = nil }

            stage = .needsSource
            let source = try await loadDay(date)
            try Task.checkCancellation()
            lastSourceDate = source.latest
            var coverage = " · 当日可读文本 " + String(source.messages.count) + " 条"
            if !source.coverage.isEmpty { coverage += " · " + source.coverage }
            if source.unresolvedGroups { coverage += " · 部分群聊无法确认本人发言，已跳过" }
            if source.needsSourceRefresh { coverage += " · 等待来源更新后补读" }
            let oldKeys = previous?.processed ?? []
            let existing = previous?.entry.items ?? []
            let plan = try await WeChatEventPlan.make(source.messages, day: day, processed: oldKeys, previous: existing)
            try Task.checkCancellation()
            guard !plan.processed.isEmpty else {
                status = "当天已读内容没有变化。" + coverage
                return source.needsSourceRefresh ? .needsSource : .ready
            }
            stage = .needsAnalysis
            status = "正在整理 " + String(plan.events.count) + " 件事…"
            // A late message can extend an earlier conversation. Never send
            // its local-only context to a model after a source switch.
            let localOnly = source.localOnly || previous?.localOnly == true
            let updated: [JournalItem]
            if localOnly {
                updated = try plan.events.map { event in
                    try Task.checkCancellation()
                    return JournalEventWriter.localExcerpt(event)
                }
            } else {
                updated = plan.events.isEmpty ? [] : try await writeEvents(plan.events)
            }
            try Task.checkCancellation()
            guard updated.map(\.id) == plan.events.map({ JournalItem.plannedID($0.id) }) else {
                throw JournalAnalysisFailure()
            }
            stage = .needsSave
            let previousText = previous?.entry.text ?? ""
            let replacementIDs = Set(updated.map(\.id))
            let items = JournalItem.chronological(existing.filter { !replacementIDs.contains($0.id) } + updated)
            let entry = Self.archive(day: day, items: items, previous: previous?.entry)
            let text = entry.text
            let page = Page(entry: entry, processed: oldKeys.union(plan.processed), latest: source.latest,
                            localOnly: localOnly ? true : nil)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(page).write(to: url, options: .atomic)
            if !text.isEmpty {
                entries.removeAll { $0.day == day }
                entries.append(entry)
                entries.sort { $0.day > $1.day }
            }
            status = (text.isEmpty ? "当日素材里没有足够明确的事情可以记录。" :
                      text == previousText ? "已核对新消息，日记内容没有变化。" : "日记已保存。") + coverage
            return source.needsSourceRefresh ? .needsSource : .ready
        } catch is CancellationError {
            status = "已取消本次生成。"
        } catch {
            status = "日记更新失败。\(error.localizedDescription)"
        }
        return stage
    }

    private static func archive(day: String, items: [JournalItem], previous: WeChatJournalEntry?) -> WeChatJournalEntry {
        var contexts = [String: String]()
        var flags = [String: Bool]()
        let lines = items.map { item in
            var line = "【\(item.section.rawValue)】"
            if let label = item.timeLabel { line += (item.minuteOfDay == nil ? "~" : "") + label + "｜" }
            if !item.title.isEmpty { line += item.title + "｜" }
            line += item.sentence
            contexts[line] = item.evidence.first?.context
            flags[line] = item.evidence.first?.isGroup
            return line
        }
        let text = lines.joined(separator: "\n")
        return WeChatJournalEntry(day: day, text: text,
                                  updatedAt: text == previous?.text ? previous?.updatedAt ?? .now : .now,
                                  contexts: contexts.isEmpty ? nil : contexts, groupFlags: flags.isEmpty ? nil : flags,
                                  events: items)
    }
}

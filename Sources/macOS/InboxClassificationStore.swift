import AppKit
import Combine

extension CaptureCategory {
    var topicLabel: String { self == .idea ? "主题" : "分类" }
}

struct DeletedInboxClassification: Codable, Equatable, Identifiable {
    let id: UUID
    let deletedAt: Date
    let category: CaptureCategory
    let section: InboxClassificationSection
    let sectionIndex: Int
    let followingSectionID: String?
    let itemID: String?
    let destinationID: String?
    let memberIDs: [String]
    var inheritedMemberIDs: Set<String>? = nil
    var mergeBatchID: UUID? = nil
    var recordBatchID: UUID? = nil

    var name: String { section.items.first(where: { $0.id == itemID })?.name ?? section.name }
    var kind: String { itemID == nil ? "分区" : "分类" }
    var expiresAt: Date { TrashRetention.expires(deletedAt) }
    var isRecoverable: Bool { expiresAt > Date() }
}

struct NoteTopicMoveUndo {
    fileprivate let originalTopics: [UUID: String?]
    let destination: String?

    var ids: Set<UUID> { Set(originalTopics.keys) }
}

@MainActor
final class InboxClassificationStore: ObservableObject {
    static let allRecordsID = "module.all"

    private struct Document: Codable, Equatable {
        var sections: [String: [InboxClassificationSection]] = [:]
        var memberships: [String: [String: String]] = [:]
        var membershipDates: [String: [String: Date]]?
        var sidebarOrders: [String: SidebarOrder]?
        var sidebarReceipts: Set<UUID>?
        var recordOrders: [String: [UUID]]?
        var ideaSortUndo: IdeaSortUndo?
        var deletedClassifications: [DeletedInboxClassification]?
        var updatedSidebarLabels: Bool?
        var separatedImportedTaskHistory: Bool?

        var itemsByID: [String: [String: InboxClassificationItem]] {
            sections.mapValues { groups in
                groups.reduce(into: [:]) { items, section in
                    for item in section.items { items[item.id] = item }
                }
            }
        }

        mutating func stampLocalMoves(from previous: Self) {
            guard memberships != previous.memberships else { return }
            let now = Date()
            for category in Set(memberships.keys).union(previous.memberships.keys) {
                let before = previous.memberships[category] ?? [:]
                let after = memberships[category] ?? [:]
                guard before != after else { continue }
                for id in Set(before.keys).union(after.keys) where before[id] != after[id] {
                    let priorDate = previous.membershipDates?[category]?[id]
                    guard membershipDates?[category]?[id] == priorDate else { continue }
                    if membershipDates == nil { membershipDates = [:] }
                    membershipDates?[category, default: [:]][id] = max(now, (priorDate ?? .distantPast).addingTimeInterval(0.001))
                }
            }
        }

        static var initial: Self {
            var doc = Self()
            doc.updatedSidebarLabels = true
            for category in CaptureCategory.filingDestinations {
                doc.sections[category.rawValue] = InboxClassificationSection.standard([], category)
            }
            return doc
        }

        mutating func updateSidebarLabels() {
            guard updatedSidebarLabels != true else { return }
            let retiredFilter = "collection.quotes"
            let renamed: [(InboxSmartFilter, String)] = [(.taskNextSeven, "最近 7 天"), (.ideaAll, "全部灵感"),
                                                         (.collectionImage, "图片")]
            for category in CaptureCategory.filingDestinations {
                let key = category.rawValue
                guard var groups = sections[key] else { continue }
                for index in groups.indices {
                    groups[index].items.removeAll { $0.id == retiredFilter }
                    for (filter, previousName) in renamed where filter.category == category {
                        if let row = groups[index].items.firstIndex(where: { $0.id == filter.rawValue && $0.name == previousName }) {
                            groups[index].items[row].name = filter.title
                        }
                    }
                }
                sections[key] = groups
            }
            deletedClassifications?.removeAll { $0.itemID == retiredFilter }
            updatedSidebarLabels = true
        }
    }

    private let url: URL
    private(set) var revision: UInt64 = 0
    @Published private var document = Document.initial {
        didSet {
            itemsByID = document.itemsByID
            revision &+= 1
        }
    }
    private lazy var itemsByID = document.itemsByID
    @Published private(set) var errorMessage: String?
    @Published private(set) var undoDeletion: DeletedInboxClassification?
    private var deletionHistory: [UUID] = []
    private var dayObserver: AnyCancellable?
    private var didReadDocument = false

    init(directory: URL) {
        url = directory.appendingPathComponent("classifications.json")
        sync()
        dayObserver = NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private func read() throws -> Document {
        do {
            var current = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
            current.updateSidebarLabels()
            let merged = CaptureBrowseCatalog(sections: current.sections, memberships: current.memberships,
                                              membershipDates: current.membershipDates).unifiedNotes
            current.sections = merged.sections
            current.memberships = merged.memberships
            current.membershipDates = merged.membershipDates
            // Older Mac integrations can change the membership table directly. Record those moves
            // before comparing a phone assignment or making another local edit.
            if didReadDocument, document.memberships != current.memberships {
                let dates = current.membershipDates
                current.stampLocalMoves(from: document)
                if dates != current.membershipDates {
                    try JSONEncoder().encode(current).write(to: url, options: .atomic)
                }
            }
            return current
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .initial
        }
    }

    func sync() {
        do {
            let latest = try read()
            if latest != document { document = latest }
            didReadDocument = true
            removeExpiredSnapshotsIfNeeded()
        } catch {
            errorMessage = "分类文件暂时无法读取。"
        }
    }

    func clearError() { errorMessage = nil }

    // Read before changing the document so another window's completed edit is preserved.
    @discardableResult
    private func change(_ edit: (inout Document) -> Bool) -> Bool {
        do {
            let previous = try read()
            var next = previous
            guard edit(&next) else { return false }
            next.stampLocalMoves(from: previous)
            next.deletedClassifications?.removeAll { !$0.isRecoverable }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
            document = next
            let recoverable = Set(recentlyDeleted.map(\.id))
            deletionHistory.removeAll { !recoverable.contains($0) }
            if let undoDeletion, !recoverable.contains(undoDeletion.id) { self.undoDeletion = nil }
            errorMessage = nil
            return true
        } catch {
            errorMessage = "无法保存分类。请检查本机存储后重试。"
            return false
        }
    }

    func sections(in category: CaptureCategory) -> [InboxClassificationSection] { document.sections[category.rawValue] ?? [] }

    var browseCatalog: CaptureBrowseCatalog {
        CaptureBrowseCatalog(sections: document.sections, memberships: document.memberships,
                             membershipDates: document.membershipDates, sidebarOrders: document.sidebarOrders,
                             sidebarReceipts: document.sidebarReceipts)
    }

    func acceptSidebar(_ entries: [SidebarAddition]) -> Bool {
        guard entries.contains(where: { document.sidebarReceipts?.contains($0.id) != true }) else { return true }
        return change { doc in
            var seen = doc.sidebarReceipts ?? []
            let fresh = entries.filter { seen.insert($0.id).inserted }
            SidebarAddition.apply(fresh, to: &doc.sections)
            doc.sidebarReceipts = seen
            return true
        }
    }

    // Adopt mobile moves in the same membership table used by drag-and-drop, AI, merge, delete and undo.
    func applyMobileTopics(_ records: [Capture]) -> Bool {
        let pending = records.filter { record in
            guard let assignment = record.topicAssignment, assignment.category.unified == record.category else { return false }
            return assignment.changedAt >= (document.membershipDates?[record.category.rawValue]?[record.id.uuidString] ?? .distantPast)
        }
        func moves(in doc: Document) -> [(String, String, String?, Date)] {
            pending.compactMap { record in
                guard let assignment = record.topicAssignment else { return nil }
                let key = assignment.category.unified.rawValue
                let id = record.id.uuidString
                let stamp = doc.membershipDates?[key]?[id] ?? .distantPast
                let target = assignment.topicID.flatMap { isTopic($0, in: assignment.category.unified, document: doc) ? $0 : nil }
                let current = doc.memberships[key]?[id] ?? ""
                guard assignment.changedAt > stamp || (assignment.changedAt == stamp && (target ?? "") > current)
                else { return nil }
                let value = target ?? (record.category == .task && record.inheritedTaskTopicID != nil ? "" : nil)
                return (key, id, value, assignment.changedAt)
            }
        }
        guard !pending.isEmpty, !moves(in: document).isEmpty else { return true }
        return change { doc in
            let updates = moves(in: doc)
            if doc.membershipDates == nil { doc.membershipDates = [:] }
            for (key, id, target, stamp) in updates {
                doc.memberships[key, default: [:]][id] = target
                doc.membershipDates?[key, default: [:]][id] = stamp
            }
            return true
        }
    }

    func orderedRecords(_ records: [Capture], in scope: String) -> [Capture] {
        guard let order = document.recordOrders?[scope] else { return records }
        let ranks = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        // Unranked records keep their default order at the top of the list.
        return records.sorted { (ranks[$0.id] ?? -1) < (ranks[$1.id] ?? -1) }
    }

    func reorderRecord(_ id: UUID, at insertion: InboxRecordInsertion, in scope: String, records: [Capture]) {
        guard id != insertion.id else { return }
        let currentIDs = records.map(\.id)
        guard currentIDs.contains(id), currentIDs.contains(insertion.id) else { return }
        change { doc in
            let saved = doc.recordOrders?[scope] ?? []
            let ranked = Set(saved)
            // Keep saved positions for records temporarily outside this scope, such as records in Recently Deleted.
            let existing = currentIDs.filter { !ranked.contains($0) } + saved
            var order = existing.filter { $0 != id }
            guard let target = order.firstIndex(of: insertion.id) else { return false }
            order.insert(id, at: target + (insertion.before ? 0 : 1))
            let current = Set(currentIDs)
            guard order.filter({ current.contains($0) }) != existing.filter({ current.contains($0) }) else { return false }
            var orders = doc.recordOrders ?? [:]
            orders[scope] = order
            doc.recordOrders = orders
            return true
        }
    }

    func separateImportedTaskHistory(records: [Capture]) {
        guard document.separatedImportedTaskHistory != true else { return }
        let key = CaptureCategory.task.rawValue
        let historyID = "task.importedHistory"
        change { doc in
            guard doc.separatedImportedTaskHistory != true, var groups = doc.sections[key],
                  !groups.contains(where: { $0.id == historyID }) else { return false }
            let memberships = doc.memberships[key] ?? [:]
            var archivedListIDs: Set<String> = []
            var activeListIDs: Set<String> = []
            for record in records where record.kind == .task {
                guard let id = memberships[record.id.uuidString] ?? record.inheritedTaskTopicID else { continue }
                if record.archivedTaskStatus == nil { activeListIDs.insert(id) }
                else { archivedListIDs.insert(id) }
            }
            let historyOnly = archivedListIDs.subtracting(activeListIDs)
            var history: [InboxClassificationItem] = []
            for index in groups.indices where groups[index].name == "滴答清单" || groups[index].name.hasPrefix("滴答清单 ·") {
                let moved = groups[index].items.filter { $0.smart == nil && historyOnly.contains($0.id) }
                guard !moved.isEmpty else { continue }
                history.append(contentsOf: moved)
                groups[index].items.removeAll { $0.smart == nil && historyOnly.contains($0.id) }
                if groups[index].items.contains(where: { activeListIDs.contains($0.id) }) { groups[index].collapsed = false }
            }
            guard !history.isEmpty else { return false }
            groups.append(.init(id: historyID, name: "迁移历史", collapsed: true, items: history))
            doc.sections[key] = groups
            doc.separatedImportedTaskHistory = true
            return true
        }
    }

    var recentlyDeleted: [DeletedInboxClassification] {
        (document.deletedClassifications ?? []).filter(\.isRecoverable).sorted { $0.deletedAt > $1.deletedAt }
    }

    var nextTrashExpiration: Date? { document.deletedClassifications?.map(\.expiresAt).min() }

    func removeExpiredSnapshotsIfNeeded() {
        guard let deadline = nextTrashExpiration, deadline <= Date() else { return }
        change { doc in
            doc.deletedClassifications?.contains(where: { !$0.isRecoverable }) == true
        }
    }

    func purgeDeleted(_ ids: Set<UUID>) -> Bool {
        guard !ids.isEmpty else { return false }
        let removed = change { doc in
            let available = Set((doc.deletedClassifications ?? []).map(\.id))
            guard ids.isSubset(of: available) else { return false }
            doc.deletedClassifications?.removeAll { ids.contains($0.id) }
            return true
        }
        if !removed, errorMessage == nil { errorMessage = "最近删除中的分区或分类已变化，请重新选择。" }
        return removed
    }

    var latestUndoDate: Date? {
        let removals = recentlyDeleted
        return deletionHistory.reversed().compactMap { id in removals.first(where: { $0.id == id })?.deletedAt }.first
    }

    func undoLastDeletion(store: CaptureStore) -> Bool {
        let available = Dictionary(uniqueKeysWithValues: recentlyDeleted.map { ($0.id, $0) })
        guard let entry = deletionHistory.reversed().lazy.compactMap({ available[$0] }).first else { return false }
        return undoClassificationDeletion(entry, store: store)
    }

    @discardableResult
    func undoClassificationDeletion(_ deletion: DeletedInboxClassification, store: CaptureStore) -> Bool {
        let related: Set<UUID>
        if let batch = deletion.mergeBatchID {
            related = Set(recentlyDeleted.filter { $0.mergeBatchID == batch }.map(\.id))
        } else {
            related = [deletion.id]
        }
        guard restoreDeleted(related) else { return false }
        let records = deletedRecords(for: deletion, store: store)
        return records.isEmpty || store.restoreDeleted(records)
    }

    func deletedRecords(for deletion: DeletedInboxClassification, store: CaptureStore) -> Set<UUID> {
        guard let batch = deletion.recordBatchID else { return [] }
        return Set(store.recentlyDeleted.filter { $0.batchID == batch && $0.isRecoverable }.map(\.id))
    }

    func dismissUndoNotice(_ deletion: DeletedInboxClassification) {
        if undoDeletion?.id == deletion.id { undoDeletion = nil }
    }

    func topics(in category: CaptureCategory) -> [InboxClassificationItem] {
        sections(in: category).flatMap(\.items).filter { $0.smart == nil }
    }

    var latestIdeaSort: IdeaSortUndo? { document.ideaSortUndo }

    func finishIdeaSort(_ undo: IdeaSortUndo) {
        guard undo.pendingAudio == true else { return }
        change { doc in
            guard doc.ideaSortUndo == undo else { return false }
            doc.ideaSortUndo?.pendingAudio = nil
            return true
        }
    }

    func undoIdeaSort(_ undo: IdeaSortUndo, restoring previous: IdeaSortUndo? = nil) -> Bool {
        change { doc in
            guard doc.ideaSortUndo == undo else { return false }
            let key = CaptureCategory.idea.rawValue
            var memberships = doc.memberships[key] ?? [:]
            for (record, topic) in undo.assignments where memberships[record] == topic {
                memberships.removeValue(forKey: record)
            }
            let occupied = Set(memberships.values)
            let createdTopics = Set(undo.topics)
            let createdSections = Set(undo.sections)
            var groups = doc.sections[key] ?? []
            for index in groups.indices {
                groups[index].items.removeAll { createdTopics.contains($0.id) && !occupied.contains($0.id) }
            }
            groups.removeAll { createdSections.contains($0.id) && $0.items.isEmpty }
            doc.sections[key] = groups
            doc.memberships[key] = memberships
            doc.ideaSortUndo = previous
            return true
        }
    }

    func item(_ id: String, in category: CaptureCategory) -> InboxClassificationItem? {
        itemsByID[category.rawValue]?[id]
    }

    func hasItem(_ id: String, in category: CaptureCategory) -> Bool {
        item(id, in: category) != nil
    }

    func effectiveSelection(in category: CaptureCategory, selection: String?) -> String {
        if let selection, selection == Self.allRecordsID || hasItem(selection, in: category) { return selection }
        let initial = InboxSmartFilter.initial(for: category).rawValue
        return hasItem(initial, in: category) ? initial : Self.allRecordsID
    }

    func selection(for record: Capture) -> String {
        let category = record.category
        if let topic = topicID(for: record), hasItem(topic, in: category) { return topic }
        let preferred: InboxSmartFilter = category == .task && record.completed ? .taskCompleted : .initial(for: category)
        return hasItem(preferred.rawValue, in: category) ? preferred.rawValue : Self.allRecordsID
    }

    func selectedTopic(in category: CaptureCategory, selection: String?) -> String? {
        guard let selection, InboxSmartFilter(rawValue: selection) == nil, hasItem(selection, in: category) else { return nil }
        return selection
    }

    func title(in category: CaptureCategory, selection: String?) -> String {
        let id = effectiveSelection(in: category, selection: selection)
        return item(id, in: category)?.name ?? "全部" + category.label
    }

    func counts(for records: [Capture], in category: CaptureCategory, now: Date = Date(), calendar: Calendar = .current) -> [String: Int] {
        let filters = InboxSmartFilter.allCases.filter { $0.category == category && !$0.isUnsorted && hasItem($0.rawValue, in: category) }
        let dates = InboxSmartFilter.DateRanges(now: now, calendar: calendar)
        var counts: [String: Int] = [:]
        for record in records where record.category == category {
            let topic = topicID(for: record)
            if let topic { counts[topic, default: 0] += 1 }
            for filter in filters where filter.matches(record, hasTopic: topic != nil, dates: dates) {
                counts[filter.rawValue, default: 0] += 1
            }
        }
        return counts
    }

    func topicID(for record: Capture) -> String? {
        let category = record.category
        if let id = document.memberships[category.rawValue]?[record.id.uuidString] {
            guard !id.isEmpty, let topic = item(id, in: category), topic.smart == nil else { return nil }
            return id
        }
        guard category == .task, let inherited = record.inheritedTaskTopicID,
              hasItem(inherited, in: .task) else { return nil }
        return inherited
    }

    func includes(_ record: Capture, in category: CaptureCategory, selection: String?,
                  now: Date = Date(), calendar: Calendar = .current) -> Bool {
        let id = effectiveSelection(in: category, selection: selection)
        return includes(record, in: category, resolvedID: id, smart: InboxSmartFilter(rawValue: id),
                        dates: .init(now: now, calendar: calendar))
    }

    // Resolve the selection once per list, not for every record in the store.
    func records(_ records: [Capture], in category: CaptureCategory, selection: String?,
                 now: Date, calendar: Calendar) -> [Capture] {
        let id = effectiveSelection(in: category, selection: selection)
        let smart = InboxSmartFilter(rawValue: id)
        let dates = InboxSmartFilter.DateRanges(now: now, calendar: calendar)
        return records.filter {
            includes($0, in: category, resolvedID: id, smart: smart, dates: dates)
        }
    }

    private func includes(_ record: Capture, in category: CaptureCategory, resolvedID id: String,
                          smart: InboxSmartFilter?, dates: InboxSmartFilter.DateRanges) -> Bool {
        guard record.category == category else { return false }
        if id == Self.allRecordsID { return true }
        if let smart {
            let hasTopic = smart.isUnsorted && topicID(for: record) != nil
            return smart.category == category && smart.matches(record, hasTopic: hasTopic, dates: dates)
        }
        return topicID(for: record) == id
    }

    private func isTopic(_ id: String, in category: CaptureCategory, document: Document) -> Bool {
        document.sections[category.rawValue]?.contains { section in
            section.items.contains { $0.id == id && $0.smart == nil }
        } == true
    }

    @discardableResult
    func move(_ record: Capture, to topicID: String?) -> Bool {
        change { doc in assign(record, to: topicID, in: &doc) }
    }

    // Drag and undo can both outlive the folder assignment they were based on.
    // Check the source inside the read-before-write transaction, including a
    // newer assignment arriving from iPhone, before changing membership.
    func moveOnBoard(_ record: Capture, from source: String?, to destination: String?) -> Bool {
        guard source != destination, record.archivedTaskStatus == nil else { return false }
        return change { doc in
            let live = CaptureBrowseCatalog(sections: doc.sections, memberships: doc.memberships,
                                            membershipDates: doc.membershipDates)
            guard live.resolvedTopicID(for: record) == source else { return false }
            if let destination, doc.sections[record.category.rawValue]?.contains(where: { group in
                group.id == "task.importedHistory" && group.items.contains { $0.id == destination }
            }) == true { return false }
            return assign(record, to: destination, in: &doc)
        }
    }

    private func assign(_ record: Capture, to topicID: String?, in doc: inout Document) -> Bool {
        let category = record.category
        if let topicID, !isTopic(topicID, in: category, document: doc) { return false }
        let explicitRemoval = category == .task && record.inheritedTaskTopicID != nil
        doc.memberships[category.rawValue, default: [:]][record.id.uuidString] = topicID ?? (explicitRemoval ? "" : nil)
        return true
    }

    func moveNotes(_ ids: Set<UUID>, to topicID: String?) -> NoteTopicMoveUndo? {
        let key = CaptureCategory.idea.rawValue
        var originals: [UUID: String?] = [:]
        let saved = change { doc in
            if let topicID, !isTopic(topicID, in: .idea, document: doc) { return false }
            var memberships = doc.memberships[key] ?? [:]
            for id in ids {
                let prior = memberships[id.uuidString]
                guard prior != topicID else { continue }
                originals.updateValue(prior, forKey: id)
                memberships[id.uuidString] = topicID
            }
            guard !originals.isEmpty else { return false }
            doc.memberships[key] = memberships
            return true
        }
        return saved ? NoteTopicMoveUndo(originalTopics: originals, destination: topicID) : nil
    }

    func undoNoteTopicMove(_ undo: NoteTopicMoveUndo, records: [Capture]) -> Bool {
        let notes = Set(records.lazy.filter { $0.category == .idea }.map(\.id))
        guard undo.ids.isSubset(of: notes) else {
            errorMessage = "这批笔记中有记录已转为其他类型或被删除，无法整批撤销。"
            return false
        }
        let key = CaptureCategory.idea.rawValue
        return change { doc in
            var memberships = doc.memberships[key] ?? [:]
            guard undo.originalTopics.keys.allSatisfy({ memberships[$0.uuidString] == undo.destination }) else {
                errorMessage = "这批笔记的主题已再次变更，无法整批撤销。"
                return false
            }
            let originalTopics = Set(undo.originalTopics.values.compactMap { $0 }.filter { !$0.isEmpty })
            guard originalTopics.allSatisfy({ isTopic($0, in: .idea, document: doc) }) else {
                errorMessage = "有原主题已不存在，恢复主题后可以再撤销归类。"
                return false
            }
            for (id, topic) in undo.originalTopics { memberships[id.uuidString] = topic }
            doc.memberships[key] = memberships
            return true
        }
    }

    @discardableResult
    func addSection(_ name: String, in category: CaptureCategory) -> Bool {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        return change { doc in
            doc.sections[category.rawValue, default: []].append(.init(id: UUID().uuidString, name: title, items: []))
            return true
        }
    }

    @discardableResult
    func addTopic(_ name: String, to sectionID: String?, in category: CaptureCategory, assigning record: Capture? = nil,
                  appearance: TopicAppearance? = nil) -> String? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, record == nil || record?.category == category else { return nil }
        let id = UUID().uuidString
        let saved = change { doc in
            let key = category.rawValue
            let item = InboxClassificationItem(id: id, name: title, appearance: appearance)
            if let sectionID {
                guard let index = doc.sections[key]?.firstIndex(where: { $0.id == sectionID && !$0.reserved }) else { return false }
                doc.sections[key]?[index].items.append(item)
                doc.sections[key]?[index].collapsed = false
            } else {
                guard doc.sections[key, default: []].isEmpty else { return false }
                doc.sections[key] = [.ungrouped(in: category, items: [item])]
            }
            if let record { doc.memberships[key, default: [:]][record.id.uuidString] = id }
            return true
        }
        return saved ? id : nil
    }

    func styleTopic(_ item: InboxClassificationItem, in category: CaptureCategory, look: TopicAppearance) -> Bool {
        editSections(in: category) { groups in
            for i in groups.indices {
                if let j = groups[i].items.firstIndex(where: { $0.id == item.id && $0.smart == nil }) {
                    guard groups[i].items[j].appearance == item.appearance else { return false }
                    groups[i].items[j].appearance = look.saved(after: item.appearance)
                    return true
                }
            }
            return false
        }
    }

    @discardableResult
    func rename(_ id: String, to newName: String, in category: CaptureCategory) -> Bool {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        return editSections(in: category) { sections in
            for i in sections.indices {
                if sections[i].id == id {
                    guard !sections[i].isUngrouped, !sections[i].reserved else { return false }
                    sections[i].name = name
                    return true
                }
                if let j = sections[i].items.firstIndex(where: { $0.id == id }) {
                    guard sections[i].items[j].smart == nil else { return false }
                    sections[i].items[j].name = name
                    return true
                }
            }
            return false
        }
    }

    @discardableResult
    func deleteItem(_ id: String, in category: CaptureCategory) -> Bool {
        deleteItem(id, in: category, contents: nil)
    }

    func recordIDs(in itemID: String, category: CaptureCategory, records: [Capture]) -> Set<UUID> {
        Self.recordIDs(in: itemID, category: category, records: records, memberships: document.memberships[category.rawValue] ?? [:])
    }

    private static func recordIDs(in itemID: String, category: CaptureCategory, records: [Capture],
                                  memberships: [String: String]) -> Set<UUID> {
        Set(records.lazy.filter { record in
            guard record.category == category else { return false }
            return (memberships[record.id.uuidString] ?? (category == .task ? record.inheritedTaskTopicID : nil)) == itemID
        }.map(\.id))
    }

    @discardableResult
    func deleteItemAndRecords(_ id: String, in category: CaptureCategory, confirmedIDs: Set<UUID>, store: CaptureStore) -> Bool {
        sync()
        let records = store.records
        let changed = "分类内的记录已变化，请重新确认删除。"
        guard !confirmedIDs.isEmpty, InboxSmartFilter(rawValue: id) == nil, hasItem(id, in: category),
              recordIDs(in: id, category: category, records: records) == confirmedIDs else {
            errorMessage = changed
            return false
        }
        let batch = UUID()
        guard store.deleteRecords(confirmedIDs, batchID: batch) else { return false }
        if deleteItem(id, in: category, contents: (batch, records, confirmedIDs)) { return true }
        let restored = store.restoreDeleted(confirmedIDs)
        if restored {
            errorMessage = errorMessage ?? changed
        } else {
            errorMessage = "分类删除失败。记录可在「最近删除」中恢复。"
        }
        return false
    }

    private func deleteItem(_ id: String, in category: CaptureCategory,
                            contents: (batch: UUID, records: [Capture], ids: Set<UUID>)?) -> Bool {
        guard InboxSmartFilter(rawValue: id) == nil else { return false }
        return recordDeletion { doc in
            let key = category.rawValue
            guard var sections = doc.sections[key],
                  let i = sections.firstIndex(where: { $0.items.contains { $0.id == id } }) else { return nil }
            if let contents {
                guard Self.recordIDs(in: id, category: category, records: contents.records,
                                     memberships: doc.memberships[key] ?? [:]) == contents.ids else { return nil }
            }
            let deletion = DeletedInboxClassification(
                id: UUID(), deletedAt: Date(), category: category, section: sections[i], sectionIndex: i,
                followingSectionID: sections.dropFirst(i + 1).first?.id, itemID: id, destinationID: nil,
                memberIDs: (doc.memberships[key] ?? [:]).filter { $0.value == id }.map(\.key),
                recordBatchID: contents?.batch)
            sections[i].items.removeAll { $0.id == id }
            if sections[i].isUngrouped && sections[i].items.isEmpty { sections.remove(at: i) }
            doc.sections[key] = sections
            if let memberships = doc.memberships[key] {
                if category == .task {
                    // A recurring task moved away from its inherited classification stays unfiled.
                    doc.memberships[key] = memberships.mapValues { $0 == id ? "" : $0 }
                } else {
                    doc.memberships[key] = memberships.filter { $0.value != id }
                }
            }
            return deletion
        }
    }

    func mergeTaskClassifications(in sectionID: String, expectedItems: [InboxClassificationItem],
                                  moves: [String: String], records: [Capture]) -> Set<UUID>? {
        guard !moves.isEmpty else { return [] }
        let sources = Set(moves.keys)
        let targets = Set(moves.values)
        guard sources.isDisjoint(with: targets) else { return nil }
        let batch = UUID()
        let date = Date()
        var snapshots: [DeletedInboxClassification] = []
        let saved = change { doc in
            let key = CaptureCategory.task.rawValue
            guard var sections = doc.sections[key], let index = sections.firstIndex(where: { $0.id == sectionID }),
                  sections[index].items == expectedItems else { return false }
            let section = sections[index]
            let customIDs = Set(section.items.filter { $0.smart == nil }.map(\.id))
            guard sources.isSubset(of: customIDs), targets.isSubset(of: customIDs) else { return false }

            var memberships = doc.memberships[key] ?? [:]
            let inherited = Dictionary(grouping: records.filter { record in
                record.category == .task && memberships[record.id.uuidString] == nil
                    && record.inheritedTaskTopicID.map(sources.contains) == true
            }, by: \.inheritedTaskTopicID)
            let explicit = Dictionary(grouping: memberships.filter { sources.contains($0.value) }, by: \.value)
            for item in section.items {
                guard let target = moves[item.id] else { continue }
                let inheritedIDs = Set((inherited[item.id] ?? []).map { $0.id.uuidString })
                let members = Set((explicit[item.id] ?? []).map(\.key)).union(inheritedIDs)
                for member in members { memberships[member] = target }
                snapshots.append(.init(id: UUID(), deletedAt: date, category: .task, section: section,
                                       sectionIndex: index, followingSectionID: sections.dropFirst(index + 1).first?.id,
                                       itemID: item.id, destinationID: target, memberIDs: members.sorted(),
                                       inheritedMemberIDs: inheritedIDs, mergeBatchID: batch))
            }
            sections[index].items.removeAll { sources.contains($0.id) }
            doc.sections[key] = sections
            doc.memberships[key] = memberships
            doc.deletedClassifications = (doc.deletedClassifications ?? []) + snapshots
            return true
        }
        guard saved else { return nil }
        let ids = snapshots.map(\.id)
        deletionHistory.append(contentsOf: ids)
        undoDeletion = snapshots.last
        return Set(ids)
    }

    private func destination(for source: Int, in sections: [InboxClassificationSection]) -> Int? {
        if let next = sections.indices.dropFirst(source + 1).first(where: { !sections[$0].isUngrouped && !sections[$0].reserved }) { return next }
        if let previous = sections.indices.prefix(source).last(where: { !sections[$0].isUngrouped && !sections[$0].reserved }) { return previous }
        return sections.firstIndex(where: \.isUngrouped)
    }

    func destinationForDeletingSection(_ id: String, in category: CaptureCategory) -> InboxClassificationSection? {
        let sections = sections(in: category)
        guard let source = sections.firstIndex(where: { $0.id == id && !$0.isUngrouped && !$0.reserved }),
              let target = destination(for: source, in: sections) else { return nil }
        return sections[target]
    }

    @discardableResult
    func deleteSection(_ id: String, in category: CaptureCategory, revealing selectedID: String? = nil) -> Bool {
        recordDeletion { doc in
            let key = category.rawValue
            guard var sections = doc.sections[key],
                  let source = sections.firstIndex(where: { $0.id == id && !$0.isUngrouped && !$0.reserved }) else { return nil }
            let target = destination(for: source, in: sections)
            let items = sections[source].items
            let deletion = DeletedInboxClassification(
                id: UUID(), deletedAt: Date(), category: category, section: sections[source], sectionIndex: source,
                followingSectionID: sections.dropFirst(source + 1).first?.id, itemID: nil,
                destinationID: target.map { sections[$0].id } ?? (items.isEmpty ? nil : category.rawValue + ".ungrouped"),
                memberIDs: [])
            if !items.isEmpty, let target {
                if target > source { sections[target].items.insert(contentsOf: items, at: 0) }
                else { sections[target].items.append(contentsOf: items) }
                if items.contains(where: { $0.id == selectedID }) { sections[target].collapsed = false }
            }
            sections.remove(at: source)
            if !items.isEmpty && target == nil {
                sections.insert(.ungrouped(in: category, items: items), at: source)
            }
            doc.sections[key] = sections
            return deletion
        }
    }

    private func recordDeletion(_ remove: (inout Document) -> DeletedInboxClassification?) -> Bool {
        var removed: DeletedInboxClassification?
        let saved = change { doc in
            guard let deletion = remove(&doc) else { return false }
            doc.deletedClassifications = (doc.deletedClassifications ?? []) + [deletion]
            removed = deletion
            return true
        }
        if let removed, saved {
            deletionHistory.append(removed.id)
            undoDeletion = removed
        }
        return saved
    }

    @discardableResult
    func restoreDeleted(_ ids: Set<UUID>) -> Bool {
        guard !ids.isEmpty else { return false }
        let restored = change { doc in
            let snapshots = (doc.deletedClassifications ?? []).filter { ids.contains($0.id) && $0.isRecoverable }
            guard snapshots.count == ids.count else { return false }
            for entry in snapshots.reversed() { restore(entry, in: &doc) }
            doc.deletedClassifications?.removeAll { ids.contains($0.id) }
            return true
        }
        if !restored, errorMessage == nil { errorMessage = "部分分区或分类已恢复或超出保留期，请重新选择。" }
        return restored
    }

    private func restore(_ entry: DeletedInboxClassification, in doc: inout Document) {
        let key = entry.category.rawValue
        var sections = doc.sections[key] ?? []
        if let itemID = entry.itemID, let position = entry.section.items.firstIndex(where: { $0.id == itemID }) {
            if !sections.contains(where: { $0.items.contains(where: { $0.id == itemID }) }) {
                let source = restoreSectionShell(entry, in: &sections)
                let next = entry.section.items.dropFirst(position + 1).lazy
                    .compactMap { item in sections[source].items.firstIndex(where: { $0.id == item.id }) }.first
                sections[source].items.insert(entry.section.items[position],
                                              at: next ?? min(position, sections[source].items.count))
            }
            var memberships = doc.memberships[key] ?? [:]
            let expected = entry.destinationID ?? (entry.category == .task ? "" : nil)
            for id in entry.memberIDs where memberships[id] == expected {
                memberships[id] = entry.inheritedMemberIDs?.contains(id) == true ? nil : itemID
            }
            doc.memberships[key] = memberships
        } else {
            let originalOrder = entry.section.items.map(\.id)
            if let destinationIndex = sections.firstIndex(where: { $0.id == entry.destinationID }) {
                let ids = Set(originalOrder)
                let returning = sections[destinationIndex].items.filter { ids.contains($0.id) }
                sections[destinationIndex].items.removeAll { ids.contains($0.id) }
                if sections[destinationIndex].isUngrouped && sections[destinationIndex].items.isEmpty {
                    sections.remove(at: destinationIndex)
                }
                let source = restoreSectionShell(entry, in: &sections)
                let byID = Dictionary(returning.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                sections[source].items.insert(contentsOf: originalOrder.compactMap { byID[$0] }, at: 0)
            } else {
                _ = restoreSectionShell(entry, in: &sections)
            }
        }
        doc.sections[key] = sections
    }

    private func restoreSectionShell(_ entry: DeletedInboxClassification, in sections: inout [InboxClassificationSection]) -> Int {
        if let index = sections.firstIndex(where: { $0.id == entry.section.id }) { return index }
        let original = sections.firstIndex(where: { $0.id == entry.followingSectionID }) ?? min(entry.sectionIndex, sections.count)
        let index = max(original, sections.prefix(while: \.isPinned).count)
        var shell = entry.section
        shell.items = []
        sections.insert(shell, at: index)
        return index
    }

    func toggleSection(_ id: String, in category: CaptureCategory) {
        editSections(in: category) { sections in
            guard let i = sections.firstIndex(where: { $0.id == id && !$0.isHeaderless }) else { return false }
            sections[i].collapsed.toggle()
            return true
        }
    }

    @discardableResult
    func moveSection(_ id: String, before target: String?, in category: CaptureCategory) -> Bool {
        reorder(id, section: nil, before: target, category: category)
    }

    @discardableResult
    func moveItem(_ id: String, to sectionID: String, before target: String?, in category: CaptureCategory) -> Bool {
        reorder(id, section: sectionID, before: target, category: category)
    }

    private func reorder(_ id: String, section: String?, before target: String?, category: CaptureCategory) -> Bool {
        let key = category.rawValue
        return change { doc in
            guard var groups = doc.sections[key], SidebarOrder.move(id, section: section, before: target, in: &groups) else { return false }
            doc.sections[key] = groups
            if doc.sidebarOrders == nil { doc.sidebarOrders = [:] }
            let order = SidebarOrder(groups, after: doc.sidebarOrders?[key])
            doc.sidebarOrders?[key] = order
            return true
        }
    }

    func applySidebarOrders(_ orders: [String: SidebarOrder]) -> Bool {
        guard orders.contains(where: { $0.value.newer(than: document.sidebarOrders?[$0.key]) && document.sections[$0.key] != nil }) else { return true }
        return change { doc in
            if doc.sidebarOrders == nil { doc.sidebarOrders = [:] }
            for (key, order) in orders where order.newer(than: doc.sidebarOrders?[key]) {
                guard let groups = doc.sections[key] else { continue }
                doc.sections[key] = order.applying(to: groups)
                doc.sidebarOrders?[key] = order
            }
            return true
        }
    }

    @discardableResult
    private func editSections(in category: CaptureCategory, _ edit: (inout [InboxClassificationSection]) -> Bool) -> Bool {
        change { doc in
            guard var sections = doc.sections[category.rawValue], edit(&sections) else { return false }
            doc.sections[category.rawValue] = sections
            return true
        }
    }

    func recordMenu(for record: Capture) -> RecordMenuAction {
        let groups = sections(in: record.category)
        let current = topicID(for: record)
        var actions: [RecordMenuAction] = []
        if current != nil {
            actions.append(RecordMenuAction("移回待分类", symbol: "tray") { self.move(record, to: nil) })
        }
        for section in groups {
            let items = section.items.filter { $0.smart == nil }
            if !items.isEmpty {
                actions.append(RecordMenuAction(section.name, children: items.map { item in
                    RecordMenuAction.command(item.name, icon: .symbol(item.symbol), checked: current == item.id) { self.move(record, to: item.id) }
                }))
            }
        }
        actions.append(RecordMenuAction("新建" + record.category.topicLabel + "…", symbol: "folder.badge.plus") {
            self.promptForTopic(for: record)
        })
        return RecordMenuAction(record.category == .idea ? "归入主题" : "移至分类", children: actions)
    }

    func promptForTopic(for record: Capture) {
        let groups = sections(in: record.category).filter { !$0.reserved }
        let label = record.category.topicLabel
        let alert = NSAlert()
        alert.messageText = "新建" + label
        let name = NSTextField(string: "")
        name.placeholderString = label + "名称"
        let section = NSPopUpButton()
        let sectionMenu = NSMenu()
        for group in groups {
            sectionMenu.addItem(withTitle: group.name, action: nil, keyEquivalent: "").image = NevenActionIcon.folder.template(16)
        }
        section.menu = sectionMenu
        let fields: [NSView]
        if groups.isEmpty {
            alert.informativeText = "新" + label + "将保存在「未分区」。"
            fields = [name]
        } else {
            section.selectItem(at: groups.firstIndex { $0.id == record.category.rawValue + ".topics" } ?? 0)
            fields = [section, name]
        }
        let stack = NSStackView(views: fields)
        stack.orientation = .vertical
        stack.alignment = .width
        stack.frame = NSRect(x: 0, y: 0, width: 250, height: groups.isEmpty ? 26 : 57)
        alert.accessoryView = stack
        let confirm = alert.addButton(withTitle: "创建并移入")
        confirm.isEnabled = false
        let change = NotificationCenter.default.addObserver(forName: NSControl.textDidChangeNotification, object: name, queue: .main) { _ in
            MainActor.assumeIsolated { confirm.isEnabled = !name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        defer { NotificationCenter.default.removeObserver(change) }
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = name
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let target = groups.indices.contains(section.indexOfSelectedItem) ? groups[section.indexOfSelectedItem].id : nil
        _ = addTopic(name.stringValue, to: target, in: record.category, assigning: record)
    }
}

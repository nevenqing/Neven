import SwiftUI

@MainActor
final class WorkspaceAIChat: ObservableObject {
    struct Message: Identifiable {
        let id = UUID()
        let service: AIContentService
        let question: String
        let answer: String
        let coverage: String
        var references: [WorkspaceAIItem] = []
        let availableIDs: Set<UUID>
    }

    struct Proposal: Identifiable {
        let id = UUID()
        let change: WorkspaceAIReply.Change
        let record: WorkspaceAIItem?
        var selected = true

        var title: String { record?.title ?? change.value }
        var detail: String {
            switch change.action {
            case .move: change.destination.isEmpty ? "移出当前分类" : change.destination
            case .group: change.group
            case .rename, .rewrite: change.value
            case .schedule: change.value.isEmpty ? "清除日期" : change.value
            case .transcribe: "保留转写文字，移除录音附件"
            case .create: change.detail
            default: change.detail
            }
        }
    }

    private enum Revision: Equatable {
        case record(Date, String?)
        case deleted(Date)
        case clipboard(Date, [UUID])
    }

    @Published var input = ""
    @Published private(set) var messages: [Message] = []
    @Published var proposals: [Proposal] = []
    @Published private(set) var progress: String?
    @Published private(set) var successID: String?
    @Published private(set) var error: String?
    @Published private(set) var appliedMessage: String?
    @Published private(set) var applying = false
    @Published private(set) var pendingQuestion: String?
    @Published var cleanupPlan: TaskPartitionCleanup?
    @Published private(set) var cleanupReceipt: TaskPartitionCleanup.Receipt?
    private let scope: WorkspaceAIScope
    private var job: Task<Void, Never>?
    private var revisions: [UUID: Revision] = [:]

    init(scope: WorkspaceAIScope) { self.scope = scope }

    var canPreviewCleanup: Bool {
        if case .section(.task, _) = scope { return true }
        return false
    }

    func send(store: CaptureStore, classifications: InboxClassificationStore, clipboard: ClipboardStore, list: [Capture],
              shortcut: String? = nil) {
        let request = (shortcut ?? input).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, job == nil else { return }
        if shortcut == nil, scope.category == .task, TaskPartitionCleanup.matchesRequest(request) {
            guard canPreviewCleanup else {
                error = "请在读取范围选择整个任务分区，再生成整理预览。"
                return
            }
            input = ""
            previewCleanup(store: store, classifications: classifications)
            return
        }
        guard let scopeTitle = scope.title(in: classifications),
              let records = scope.records(from: store.records, list: list, in: classifications) else {
            error = "这个范围已不可用，请重新选择。"
            return
        }
        var items: [WorkspaceAIItem] = []
        var snapshot: [UUID: Revision] = [:]
        let categories = scope.category.map { [$0] } ?? CaptureCategory.filingDestinations
        let topics = categories.flatMap { category in
            classifications.sections(in: category).flatMap { section in
                section.items.filter { $0.smart == nil }.map {
                    (id: $0.id, section: section.id, path: section.name + " / " + $0.name,
                     display: category.label + " / " + section.name + " / " + $0.name)
                }
            }
        }
        let knownTopics = Dictionary(topics.map { ($0.id, $0.path) }, uniquingKeysWith: { first, _ in first })
        switch scope {
        case .clipboard:
            let groups = Dictionary(uniqueKeysWithValues: clipboard.collections.map { ($0.id, $0.name) })
            for entry in clipboard.entries {
                let names = entry.collectionIDs.compactMap { groups[$0] }
                items.append(.init(id: entry.id, category: "clipboard", title: String(entry.title.prefix(180)),
                                   body: Self.excerpt(entry.text ?? "", max: 2000), created: WorkspaceAI.day(entry.createdAt), due: nil,
                                   completed: nil, group: names.isEmpty ? nil : names.joined(separator: " / "),
                                   attachments: entry.fileURLs.map(\.lastPathComponent), link: entry.linkURL?.absoluteString,
                                   hasAudio: false, archived: nil))
                snapshot[entry.id] = .clipboard(entry.createdAt, entry.collectionIDs)
            }
        case .trash:
            for deletion in store.recentlyDeleted {
                items.append(Self.item(deletion.record, group: nil, expanded: false))
                snapshot[deletion.id] = .deleted(deletion.deletedAt)
            }
        default:
            for record in records {
                let topic = classifications.topicID(for: record)
                items.append(Self.item(record, group: topic.flatMap { knownTopics[$0] }, expanded: records.count == 1))
                snapshot[record.id] = .record(record.updatedAt, topic)
            }
        }
        let destinations: [String]
        switch scope {
        case .clipboard: destinations = clipboard.collections.map(\.displayName)
        case .trash: destinations = []
        case .section(_, let id): destinations = topics.filter { $0.section == id }.map(\.display)
        case .classification(_, let id): destinations = topics.filter { $0.id == id }.map(\.display)
        default: destinations = topics.map(\.display)
        }
        let availableIDs = Set(snapshot.keys)
        let service = scope.requiresLocalAnswer
            ? AIContentService(config: nil, approval: "", journal: false)
            : AIContentService.selected()
        let history = messages.filter { $0.service == service && $0.availableIDs.isSubset(of: availableIDs) }.suffix(4).flatMap { message in
            let references = message.references.prefix(30).map { $0.id.uuidString + " " + $0.title }
            return [message.question, String(message.answer.prefix(2200))] + references
        }
        if shortcut == nil { input = "" }
        error = nil
        appliedMessage = nil
        proposals = []
        cleanupPlan = nil
        revisions = [:]
        pendingQuestion = request
        progress = "正在读取范围内的记录…"
        job = Task {
            defer { progress = nil; pendingQuestion = nil; job = nil }
            do {
                let result = try await WorkspaceIntelligence.$pinned.withValue(service) {
                    try await WorkspaceAI.answer(request, history: history, scope: scope, scopeTitle: scopeTitle, items: items,
                                                 destinations: destinations) { self.progress = $0 }
                }
                try Task.checkCancellation()
                let lookup = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
                let changes = shortcut == nil ? result.reply.changes : []
                let deletes = Set(changes.filter { $0.action == .delete }.map { $0.id.lowercased() })
                var seen: Set<String> = []
                proposals = changes.compactMap { change in
                    let record = UUID(uuidString: change.id).flatMap { lookup[$0] }
                    let id = change.id.lowercased()
                    guard change.action == .delete || !deletes.contains(id) else { return nil }
                    guard Self.valid(change, record: record) else { return nil }
                    if change.action != .create, !seen.insert(id + change.action.rawValue).inserted { return nil }
                    return Proposal(change: change, record: record)
                }
                revisions = snapshot
                let counts = result.filtered ? "匹配 \(result.examined) / \(result.available) 条"
                                             : "读取 \(result.examined) 条"
                var referenced: Set<UUID> = []
                let ids = result.reply.references + proposals.compactMap { $0.record?.id }
                let references = ids.filter { referenced.insert($0).inserted }.compactMap { lookup[$0] }
                messages.append(.init(service: service, question: request, answer: result.reply.answer, coverage: service.rawValue + " · " + scopeTitle + " · " + counts,
                                      references: references, availableIDs: availableIDs))
                successID = messages.last?.id.uuidString
            } catch is CancellationError {
                if shortcut == nil { input = request }
            } catch {
                self.error = error.localizedDescription
                if shortcut == nil { input = request }
            }
        }
    }

    func cancel() {
        if !applying { job?.cancel() }
    }

    func previewCleanup(store: CaptureStore, classifications: InboxClassificationStore) {
        guard job == nil, case let .section(.task, id) = scope else { return }
        classifications.sync()
        guard let plan = TaskPartitionCleanup.preview(sectionID: id, store: store, classifications: classifications) else {
            error = "这个任务分区已不可用，请重新选择。"
            return
        }
        error = nil
        appliedMessage = nil
        proposals = []
        revisions = [:]
        cleanupPlan = plan
        guard plan.canAnalyzeClassificationNames, WorkspaceIntelligence.provider?.usesLocalWorkspace == false else {
            if !plan.merges.isEmpty || plan.candidateTaskCount > 0 { successID = UUID().uuidString }
            return
        }
        progress = "正在比较这个分区的分类…"
        let service = AIContentService.selected()
        job = Task {
            defer { progress = nil; job = nil }
            do {
                let similar = try await WorkspaceIntelligence.$pinned.withValue(service) { try await plan.similarMerges() }
                try Task.checkCancellation()
                cleanupPlan?.merges.append(contentsOf: similar)
                successID = UUID().uuidString
            } catch is CancellationError {
                cleanupPlan?.classificationAnalysisUnavailable = true
            } catch {
                cleanupPlan?.classificationAnalysisUnavailable = true
            }
        }
    }

    func applyCleanup(store: CaptureStore, classifications: InboxClassificationStore) {
        guard job == nil, let plan = cleanupPlan else { return }
        let moves = plan.mergeMoves
        let deletes = plan.taskDeletes
        guard !moves.isEmpty || !deletes.isEmpty else { return }
        classifications.sync()
        guard plan.isCurrent(store: store, classifications: classifications) else {
            error = "分区的分类或任务已变化，请重新生成预览。"
            cleanupPlan = nil
            return
        }
        error = nil
        let recordsIncludingTrash = store.records + store.recentlyDeleted.map(\.record)
        guard let merges = classifications.mergeTaskClassifications(in: plan.section.id, expectedItems: plan.section.items,
                                                                     moves: moves, records: recordsIncludingTrash) else {
            error = classifications.errorMessage ?? "分类合并失败，请重新生成预览。"
            return
        }
        if !deletes.isEmpty, !store.deleteRecords(deletes) {
            if !merges.isEmpty, !classifications.restoreDeleted(merges) {
                cleanupReceipt = .init(merges: merges, tasks: [:])
                error = "任务删除失败，已合并的分类可从这里撤销。"
            } else {
                error = "任务删除失败，分类已恢复。"
            }
            cleanupPlan = nil
            return
        }
        let removed = store.recentlyDeleted.filter { deletes.contains($0.id) }
        cleanupReceipt = .init(merges: merges, tasks: Dictionary(uniqueKeysWithValues: removed.map { ($0.id, $0.deletedAt) }))
        cleanupPlan = nil
        var summary = "已合并 \(merges.count) 个分类，删除 \(removed.count) 条任务。"
        if let remaining = TaskPartitionCleanup.preview(sectionID: plan.section.id, store: store, classifications: classifications) {
            if !remaining.merges.isEmpty || remaining.candidateTaskCount > 0 {
                summary += " 分区还有 \(remaining.merges.count) 个同名分类、\(remaining.candidateTaskCount) 条重复任务。"
            }
            if !remaining.review.isEmpty { summary += " \(remaining.review.count) 组任务待核对。" }
        }
        appliedMessage = summary
        successID = UUID().uuidString
    }

    func undoCleanup(store: CaptureStore, classifications: InboxClassificationStore) {
        guard job == nil, var receipt = cleanupReceipt else { return }
        classifications.sync()
        receipt.merges.formIntersection(classifications.recentlyDeleted.map(\.id))
        let tasks = Set(store.recentlyDeleted.filter { receipt.tasks[$0.id] == $0.deletedAt }.map(\.id))
        error = nil
        if !receipt.merges.isEmpty, !classifications.restoreDeleted(receipt.merges) {
            error = "分类恢复失败，请重试。"
            return
        }
        receipt.merges = []
        if !tasks.isEmpty, !store.restoreDeleted(tasks) {
            cleanupReceipt = receipt
            error = "任务恢复失败，请重试。"
            return
        }
        cleanupReceipt = nil
        appliedMessage = "已撤销本次整理。"
    }

    func apply(store: CaptureStore, classifications: InboxClassificationStore, clipboard: ClipboardStore) {
        let selected = proposals.filter(\.selected)
        guard job == nil, !selected.isEmpty else { return }
        guard scope.title(in: classifications) != nil else {
            error = "这个范围已不可用，请重新选择。"
            return
        }

        applying = true
        error = nil
        progress = "正在执行已确认的变更…"
        job = Task {
            defer { applying = false; progress = nil; job = nil }
            var good = 0
            var failures: [String] = []
            var recordDeletes: [Proposal] = []
            var clipboardDeletes: [Proposal] = []
            @MainActor func isCurrent(_ proposal: Proposal) -> Bool {
                guard let record = proposal.record else { return true }
                guard revision(record.id, store: store, classifications: classifications, clipboard: clipboard) == revisions[record.id] else {
                    failures.append(proposal.title + "（记录已变化）")
                    return false
                }
                return true
            }
            for proposal in selected {
                if proposal.change.action == .delete {
                    if proposal.record?.category == "clipboard" { clipboardDeletes.append(proposal) }
                    else { recordDeletes.append(proposal) }
                    continue
                }
                guard isCurrent(proposal) else { continue }
                do {
                    try await perform(proposal, store: store, classifications: classifications, clipboard: clipboard)
                    good += 1
                    if let id = proposal.record?.id {
                        revisions[id] = revision(id, store: store, classifications: classifications, clipboard: clipboard)
                    }
                } catch {
                    failures.append(proposal.title + "（" + error.localizedDescription + "）")
                }
                await Task.yield()
            }
            let sourceIDs = Set(recordDeletes.filter(isCurrent).compactMap { $0.record?.id })
            if !sourceIDs.isEmpty {
                if store.deleteRecords(sourceIDs) { good += sourceIDs.count }
                else { failures.append("删除 括号清单 记录失败") }
            }
            let clipIDs = Set(clipboardDeletes.filter(isCurrent).compactMap { $0.record?.id })
            if !clipIDs.isEmpty {
                if clipboard.deleteEntries(clipIDs) { good += clipIDs.count }
                else { failures.append("删除剪贴板记录失败") }
            }
            proposals = []
            revisions = [:]
            appliedMessage = "已完成 \(good) 项操作"
            if !failures.isEmpty { error = "未完成 " + failures.joined(separator: "、") }
            else if good > 0 { successID = UUID().uuidString }
        }
    }

    private func revision(_ id: UUID, store: CaptureStore, classifications: InboxClassificationStore,
                          clipboard: ClipboardStore) -> Revision? {
        if let record = store.records.first(where: { $0.id == id }) {
            return .record(record.updatedAt, classifications.topicID(for: record))
        }
        if let deleted = store.recentlyDeleted.first(where: { $0.id == id }) { return .deleted(deleted.deletedAt) }
        if let entry = clipboard.entries.first(where: { $0.id == id }) { return .clipboard(entry.createdAt, entry.collectionIDs) }
        return nil
    }

    private static func item(_ record: Capture, group: String?, expanded: Bool) -> WorkspaceAIItem {
        let body = record.kind == .task ? (record.taskMarkdown ?? "") : record.noteBody
        let filenames: [String]
        switch record.attachment {
        case .files(let files): filenames = files.map(\.lastPathComponent)
        case .image: filenames = ["图片"]
        case nil: filenames = []
        }
        return WorkspaceAIItem(id: record.id, category: record.category.rawValue, title: String(record.displayTitle().prefix(240)),
                               body: excerpt(body, max: expanded ? 12000 : 2200), created: WorkspaceAI.day(record.createdAt),
                               due: record.dueDate.map(WorkspaceAI.day), completed: record.kind == .task ? record.completed : nil,
                               group: group, attachments: filenames, link: record.link?.absoluteString,
                               hasAudio: IdeaAudio(record: record) != nil, archived: record.archivedTaskStatus?.label)
    }

    private static func excerpt(_ body: String, max: Int) -> String {
        guard body.count > max else { return body }
        return String(body.prefix(max * 4 / 5)) + "\n…\n" + String(body.suffix(max / 5))
    }

    private static func valid(_ change: WorkspaceAIReply.Change, record: WorkspaceAIItem?) -> Bool {
        func name(_ value: String) -> Bool {
            value.count <= 60 && value.rangeOfCharacter(from: .newlines) == nil
                && (value.isEmpty || !value.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        guard change.value.count <= 32000, change.detail.count <= 32000,
              name(change.group), name(change.section) else { return false }
        if change.action == .create {
            return CaptureCategory(rawValue: change.category) != nil && !change.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard let record else { return false }
        switch change.action {
        case .move:
            return (change.category.isEmpty || CaptureCategory(rawValue: change.category) != nil)
                && (change.section.isEmpty || !change.group.isEmpty)
        case .rename:
            return !change.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .schedule:
            return record.category == "task" && record.archived == nil && record.completed != true
                && (change.value.isEmpty || WorkspaceAI.date(change.value) != nil)
        case .complete, .reopen: return record.category == "task" && record.archived == nil
        case .group: return !change.group.isEmpty
        case .transcribe: return record.hasAudio
        default: return true
        }
    }

    private func perform(_ proposal: Proposal, store: CaptureStore, classifications: InboxClassificationStore,
                         clipboard: ClipboardStore) async throws {
        let change = proposal.change
        let failure = IdeaSortFailure("保存失败")
        if change.action == .create, let category = CaptureCategory(rawValue: change.category) {
            let text = category == .task || change.detail.isEmpty ? change.value : change.value + "\n" + change.detail
            let body = category == .task && !change.detail.isEmpty ? (title: change.value, markdown: change.detail) : nil
            guard store.add(text, kindOverride: category.kind(for: text), formattedBody: body, origin: .assistant) != nil else { throw failure }
            return
        }
        guard let id = proposal.record?.id else { throw failure }
        if change.action == .restore {
            guard store.restoreDeleted(id) else { throw failure }
            return
        }
        if change.action == .group {
            guard let group = clipboard.createCollection(change.group),
                  let entry = clipboard.entries.first(where: { $0.id == id }) else { throw failure }
            if !entry.collectionIDs.contains(group.id) { clipboard.toggleCollection(group.id, for: id) }
            guard clipboard.entries.first(where: { $0.id == id })?.collectionIDs.contains(group.id) == true else { throw failure }
            return
        }
        guard var record = store.records.first(where: { $0.id == id }) else { throw failure }
        switch change.action {
        case .move:
            let category = CaptureCategory(rawValue: change.category) ?? record.category
            if category != record.category {
                store.setCategory(category, for: id)
                guard let moved = store.records.first(where: { $0.id == id }), moved.category == category else { throw failure }
                record = moved
            }
            if !change.group.isEmpty {
                let destination = try topic(for: change, record: record, classifications: classifications)
                guard classifications.move(record, to: destination) else { throw failure }
            } else if change.category.isEmpty {
                guard classifications.move(record, to: nil) else { throw failure }
            }
        case .rename:
            if record.kind == .task {
                if let deadline = record.workspaceDeadline {
                    record.dueDate = deadline.date
                    record.manualPrecision = deadline.precision
                }
                record.text = change.value
            } else {
                record.noteMarkdown = record.noteBody
                record.noteTitle = change.value
            }
            guard store.update(record, preserveDueDate: true, preserveLink: true) else { throw failure }
        case .rewrite:
            if record.kind == .task {
                guard store.setTaskMarkdown(change.value, for: id) else { throw failure }
            } else {
                record.noteTitle = record.displayTitle()
                record.noteMarkdown = change.value
                guard store.update(record) else { throw failure }
            }
        case .schedule:
            guard store.rescheduleTask(id, to: WorkspaceAI.date(change.value)) else { throw failure }
        case .complete, .reopen:
            let completed = change.action == .complete
            guard record.kind == .task, record.archivedTaskStatus == nil else { throw failure }
            if record.completed != completed { store.toggleCompleted(id) }
            guard store.records.first(where: { $0.id == id })?.completed == completed else { throw failure }
        case .transcribe:
            guard let audio = IdeaAudio(record: record) else { throw failure }
            let transcript = try await IdeaSortSpeech.transcribe(audio.urls)
            guard store.records.first(where: { $0.id == id })?.updatedAt == record.updatedAt,
                  let audioChange = IdeaSortAudioChange(record: record, transcript: transcript),
                  store.applyIdeaSortAudio([audioChange]) else { throw failure }
        default:
            throw failure
        }
    }

    private func topic(for change: WorkspaceAIReply.Change, record: Capture,
                       classifications: InboxClassificationStore) throws -> String {
        let groups = classifications.sections(in: record.category)
        let target = change.section.trimmingCharacters(in: .whitespaces)
        let name = change.group.trimmingCharacters(in: .whitespaces)
        let matching = target.isEmpty ? groups : groups.filter { $0.name.localizedCaseInsensitiveCompare(target) == .orderedSame }
        if let item = matching.flatMap(\.items).first(where: {
            $0.smart == nil && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }) { return item.id }
        var sectionID = matching.first(where: { $0.id == record.category.rawValue + ".topics" })?.id ?? matching.first?.id
        if sectionID == nil, !target.isEmpty {
            guard classifications.addSection(target, in: record.category) else { throw IdeaSortFailure("创建分区失败") }
            sectionID = classifications.sections(in: record.category).last?.id
        }
        guard let id = classifications.addTopic(name, to: sectionID, in: record.category) else {
            throw IdeaSortFailure("创建分类失败")
        }
        return id
    }
}

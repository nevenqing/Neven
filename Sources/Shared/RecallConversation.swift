import SwiftUI

struct RecallLaunch: Identifiable {
    let id = UUID()
    let voice: Bool
    var selectedID: UUID?
    var pageTitle: String?
    var pageKey: String?
    var kind: RecallSource.Kind?
    var initialScope: RecallScope = .all
}

extension RecallSource.Kind {
    init(_ category: CaptureCategory) {
        switch category {
        case .idea, .memo: self = .note
        case .task: self = .task
        case .collection: self = .bookmark
        }
    }
}

struct RecallCorpus: Sendable {
    struct StoreVersion: Sendable {
        weak var store: CaptureStore?
        let revision: UInt64
    }

    let records: [Capture]
    let catalog: CaptureBrowseCatalog
    let pending: [CaptureBrowseCatalog.DiaryAddition]
    var focus: RecallFocus = .init()
    private(set) var version: StoreVersion?

    fileprivate func includesDiary(in scope: RecallScope) -> Bool {
        switch scope {
        case .all: true
        case .kind(let kind): kind == .diary
        case .page, .selection: focus.kind == .diary
        }
    }

    func sources(now: Date = Date(), calendar: Calendar = .current, scope: RecallScope = .all) -> [RecallSource] {
        prepare(now: now, calendar: calendar, scope: scope) { _, _, _ in nil }
    }

    fileprivate func prepare(now: Date, calendar: Calendar, scope: RecallScope,
                             reuse: (Capture, RecallSource.Kind, String) -> RecallSource?) -> [RecallSource] {
        let dates = InboxSmartFilter.DateRanges(now: now, calendar: calendar)
        // Formatting every timestamp separately is costly for a large first query.
        // Group by local calendar components, even on days with a time-zone transition.
        struct Day: Hashable {
            let year, month, day: Int
        }
        var labels = [Day: String]()
        func day(_ date: Date) -> String {
            let d = calendar.dateComponents([.year, .month, .day], from: date)
            let key = Day(year: d.year ?? 0, month: d.month ?? 0, day: d.day ?? 0)
            if let existing = labels[key] { return existing }
            let value = String(format: "%04d-%02d-%02d", key.year, key.month, key.day)
            if labels.count < 4096 { labels[key] = value }
            return value
        }
        let names = Dictionary(catalog.sections.values.flatMap { $0 }.flatMap { section in
            section.items.map { ($0.id, section.name + " / " + $0.name) }
        }, uniquingKeysWith: { a, _ in a })
        var result = [RecallSource]()
        if scope == .all {
            let lines = catalog.diary?.values.reduce(0) { $0 + $1.count } ?? 0
            result.reserveCapacity(records.count + lines + pending.count)
        }
        for record in records where record.archivedTaskStatus == nil {
            if Task.isCancelled { return [] }
            let kind = RecallSource.Kind(record.category)
            // Reject unrelated records before parsing Markdown or formatting dates.
            guard scope.includes(record.id, kind: kind, in: focus) else { continue }
            let topic = catalog.topicID(for: record).flatMap { names[$0] } ?? ""
            if let existing = reuse(record, kind, topic) {
                result.append(existing)
                continue
            }
            let text: String
            switch record.category {
            case .idea, .memo:
                text = record.unifiedNoteText
            case .collection:
                text = [record.noteTitle ?? record.text, record.collectionNote, record.noteMarkdown, record.link?.host]
                    .compactMap { $0 }.joined(separator: "\n")
            case .task:
                text = [record.taskDisplayTitle, record.taskMarkdown ?? ""].joined(separator: "\n")
            }
            let parts = text.split(maxSplits: 1, whereSeparator: \.isNewline)
            let first = parts.first.map(String.init) ?? "无标题"
            let boundary = first.index(first.startIndex, offsetBy: 100, limitedBy: first.endIndex) ?? first.endIndex
            let title = boundary == first.endIndex ? first : String(first[..<boundary])
            let body = String(first[boundary...]) + (parts.count > 1 ? "\n" + parts[1] : "")
            let isTask = kind == .task
            let due = isTask ? record.dueDate.map(day) : nil
            let completed = isTask && record.completed ? record.taskCompletedAt.map(day) : nil
            let created = day(record.createdAt)
            let time = due == nil ? "" : record.deadlineSuffix
            let status: String
            if kind != .task { status = "" }
            else if record.completed { status = "已完成" }
            else if let due { status = "未完成 · 截止 " + due + time }
            else { status = "未完成 · 无截止日期" }
            result.append(.init(id: record.id, kind: kind, day: completed ?? due ?? created,
                                title: title, detail: body,
                                topic: topic,
                                status: status, revision: record.updatedAt, done: record.completed,
                                dueDay: due, dueTime: time, createdDay: created, completedDay: completed,
                                overdue: isTask && InboxSmartFilter.taskOverdue.matches(record, hasTopic: false, dates: dates)))
        }
        guard includesDiary(in: scope) else { return result }
        var days = catalog.diary ?? [:]
        for item in pending where days[item.day]?.contains(where: { $0.id == item.id }) != true {
            if Task.isCancelled { return [] }
            days[item.day, default: []].append(item.line)
        }
        for (day, lines) in days {
            for line in lines where !line.sentence.isEmpty {
                if Task.isCancelled { return [] }
                guard scope.includes(line.id, kind: .diary, in: focus) else { continue }
                let info = ([line.section, line.time ?? ""] + line.sources).filter { !$0.isEmpty }.joined(separator: " · ")
                result.append(.init(id: line.id, kind: .diary, day: day, title: String(line.sentence.prefix(100)),
                                    detail: String(line.sentence.dropFirst(100)), topic: info, status: "", revision: nil, done: false))
            }
        }
        return result
    }

    func stillIncludes(_ source: RecallSource, in scope: RecallScope) -> Bool {
        (source.kind != .diary || includesDiary(in: scope)) &&
            scope.includes(source.id, kind: source.kind, in: focus) && stillContains(source)
    }

    func stillContains(_ source: RecallSource) -> Bool {
        if source.kind == .diary {
            let current = catalog.diary?[source.day]?.first { $0.id == source.id }
                ?? pending.first { $0.day == source.day && $0.id == source.id }?.line
            return current?.sentence == source.title + source.detail
        }
        return records.contains { $0.id == source.id && $0.updatedAt == source.revision &&
            $0.archivedTaskStatus == nil && RecallSource.Kind($0.category) == source.kind }
    }
}

extension RecallCorpus {
    @MainActor
    init(store: CaptureStore, catalog: CaptureBrowseCatalog, pending: [CaptureBrowseCatalog.DiaryAddition], focus: RecallFocus) {
        self.init(records: store.records, catalog: catalog, pending: pending, focus: focus,
                  version: .init(store: store, revision: store.recordsRevision))
    }
}

/// One evictable entry per conversation. NSCache synchronizes access, including
/// a voice interruption racing an older search. Each entry is immutable.
final class RecallSourceCache: @unchecked Sendable {
    // Match the inputs to the expensive title, Markdown and deadline parsing.
    // An edit can leave updatedAt unchanged. Keep no attachment bytes or full
    // store array, which would force copy-on-write during the next edit.
    private struct Input: Equatable {
        enum Content: Equatable {
            case task(String, String?, Date?, Bool?, CaptureDeadlinePrecision?, Date?)
            case memo(String)
            case note(String, String?, String?, URL?)
            case bookmark(String, String?, String?, URL?)
        }
        let created: Date
        let content: Content

        init?(_ record: Capture) {
            created = record.createdAt
            switch record.category {
            case .task:
                guard record.attachment == nil else { return nil }
                content = .task(record.text, record.taskMarkdown, record.dueDate, record.dueDateIsManual,
                                record.manualPrecision, record.taskCompletedAt)
            case .idea, .memo:
                if let memo = record.quickMemoText {
                    content = .memo(memo)
                } else {
                    // Unusual legacy notes assemble text from attachments or
                    // other fields. Rebuild those on a revision change.
                    guard record.attachment == nil, record.feishuMedia == nil,
                          record.noteMarkdown != nil || (record.taskMarkdown == nil && record.collectionNote == nil)
                    else { return nil }
                    let legacy = record.noteTitle == nil || record.noteMarkdown == nil ? record.text : ""
                    content = .note(legacy, record.noteTitle, record.noteMarkdown, record.link)
                }
            case .collection:
                content = .bookmark(record.noteTitle ?? record.text, record.collectionNote, record.noteMarkdown, record.link)
            }
        }
    }

    private final class Entry {
        let version: RecallCorpus.StoreVersion?
        let records: [Capture]?
        let catalog: CaptureBrowseCatalog
        let pending: [CaptureBrowseCatalog.DiaryAddition]
        let calendar: Calendar
        let today: Date
        let scope: RecallScope
        let focus: RecallFocus
        let sources: [RecallSource]
        let inputs: [Input?]

        init(_ data: RecallCorpus, calendar: Calendar, today: Date, scope: RecallScope,
             sources: [RecallSource], inputs: [Input?]) {
            version = data.version
            // A live store invalidates on every replacement. Do not pin the
            // original records or attachments across turns. For standalone
            // snapshots compare full values, since filing can leave updatedAt unchanged.
            records = data.version == nil ? data.records : nil
            let diary = data.includesDiary(in: scope)
            catalog = CaptureBrowseCatalog(diary: diary ? data.catalog.diary : nil, sections: data.catalog.sections,
                                           memberships: data.catalog.memberships, membershipDates: data.catalog.membershipDates)
            pending = diary ? data.pending : []
            self.calendar = calendar
            self.today = today
            self.scope = scope
            focus = scope == .page || scope == .selection ? data.focus : .init()
            self.sources = sources
            self.inputs = inputs
        }

        func compatible(with data: RecallCorpus, calendar: Calendar, today: Date) -> Bool {
            guard self.calendar == calendar, self.today == today else { return false }
            if let version {
                guard let store = version.store else { return false }
                return store === data.version?.store
            }
            return data.version == nil
        }

        func covers(_ data: RecallCorpus, scope requested: RecallScope) -> Bool {
            if let version {
                guard version.revision == data.version?.revision else { return false }
            } else if records != data.records { return false }
            guard catalog.sections == data.catalog.sections, catalog.memberships == data.catalog.memberships,
                  catalog.membershipDates == data.catalog.membershipDates else { return false }
            if data.includesDiary(in: requested), catalog.diary != data.catalog.diary || pending != data.pending { return false }
            switch scope {
            case .all: return true
            case .kind(let kind):
                return requested == scope || ((requested == .page || requested == .selection) && data.focus.kind == kind)
            case .page, .selection:
                guard requested == scope || (scope == .page && requested == .selection) else { return false }
                return focus.kind == data.focus.kind && focus.ids == data.focus.ids &&
                    (scope != .selection || focus.selectedID == data.focus.selectedID)
            }
        }
    }

    private let last = NSCache<NSString, Entry>()
    private let byteLimit: Int

    init(byteLimit: Int = 64 * 1024 * 1024) {
        self.byteLimit = byteLimit
    }

    func clear() {
        last.removeAllObjects()
    }

    func sources(for data: RecallCorpus, now: Date = Date(), calendar: Calendar = .current,
                 scope: RecallScope = .all) -> [RecallSource] {
        guard !Task.isCancelled else { return [] }
        let today = calendar.startOfDay(for: now)
        let previous = last.object(forKey: "sources").flatMap {
            $0.compatible(with: data, calendar: calendar, today: today) ? $0 : nil
        }
        if let entry = previous, entry.covers(data, scope: scope) {
            if entry.scope == scope { return entry.sources }
            // A wider scope was explicitly requested earlier. Narrow it again
            // using this turn's live page and selection before search or export.
            let diary = data.includesDiary(in: scope)
            var subset = [RecallSource]()
            for source in entry.sources {
                if Task.isCancelled { return [] }
                if scope == .selection && source.id != data.focus.selectedID { continue }
                if source.kind == .diary && !diary { continue }
                if scope.includes(source.id, kind: source.kind, in: data.focus) { subset.append(source) }
            }
            return subset
        }
        // Only build the lookup table on a miss. The ordered input array
        // corresponds to the records prefix, before any diary lines.
        var positions = [UUID: Int]()
        if let previous {
            positions.reserveCapacity(previous.inputs.count)
            for index in previous.inputs.indices where previous.inputs[index] != nil {
                if Task.isCancelled { return [] }
                positions[previous.sources[index].id] = index
            }
        }
        var inputs = [Input?]()
        if scope == .all { inputs.reserveCapacity(data.records.count) }
        let sources = data.prepare(now: now, calendar: calendar, scope: scope) { record, kind, topic in
            let input = Input(record)
            inputs.append(input)
            guard let input, let previous, let index = positions[record.id], previous.inputs[index] == input else { return nil }
            let old = previous.sources[index]
            guard old.kind == kind, old.revision == record.updatedAt, old.done == record.completed, old.topic == topic
            else { return nil }
            return old
        }
        guard !Task.isCancelled else { return [] }
        // Do not retain oversized libraries between turns. This budget covers
        // the derived rows and their text, excluding shared catalog storage.
        var cost = sources.capacity * MemoryLayout<RecallSource>.stride + inputs.capacity * MemoryLayout<Input?>.stride
        guard cost <= byteLimit else { clear(); return sources }
        for source in sources {
            cost += source.title.utf8.count + source.detail.utf8.count + source.topic.utf8.count + source.status.utf8.count
            if cost > byteLimit { clear(); return sources }
        }
        guard !Task.isCancelled else { return [] }
        let entry = Entry(data, calendar: calendar, today: today, scope: scope, sources: sources, inputs: inputs)
        last.setObject(entry, forKey: "sources", cost: cost)
        return sources
    }
}

/// Consent is scoped to this panel. A desktop login is never an API grant.
enum RecallResponder {
    case device
    case api(CaptureModelConfig)
    #if os(macOS) && !NEVEN_STANDALONE && !BRACKET_PUBLIC_CN
    case chatGPT
    #endif

    var label: String {
        switch self {
        case .device: "本机处理"
        case .api(let config): config.recipientName
        #if os(macOS) && !NEVEN_STANDALONE && !BRACKET_PUBLIC_CN
        case .chatGPT: "ChatGPT · Codex"
        #endif
        }
    }

    var progressText: String {
        #if os(macOS) && !NEVEN_STANDALONE && !BRACKET_PUBLIC_CN
        if case .chatGPT = self { return "正在用 ChatGPT 回答…" }
        #endif
        return "正在查阅…"
    }
}

@MainActor
final class RecallConversation: ObservableObject {
    @Published var draft = ""
    @Published private(set) var turns = [RecallTurn]()
    @Published private(set) var pending: String?
    @Published private(set) var error: String?
    private var job: Task<Void, Never>?
    private var sequence = 0
    private var interrupted: String?
    private var sourceCache = RecallSourceCache()

    func finish() {
        cancel()
        let retired = sourceCache
        sourceCache = RecallSourceCache()
        // Releasing a large number of strings should not block dismissal.
        Task.detached(priority: .utility) { retired.clear() }
    }

    func cancel() {
        sequence += 1
        job?.cancel()
        job = nil
        pending = nil
        error = nil
        interrupted = nil
    }

    func interrupt() {
        let unfinished = pending
        cancel()
        interrupted = unfinished
    }

    func ask(_ question: String, service: RecallResponder, scope: RecallScope,
             corpus: @escaping @MainActor () -> RecallCorpus, reply: @escaping @MainActor (String?) -> Void) {
        let q = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(900))
        guard !q.isEmpty, pending == nil else { return }
        let correction = interrupted
        cancel()
        error = nil
        let token = sequence
        let snapshot = corpus()
        let cache = sourceCache
        // Switching the visible scope keeps the timeline. Only consult turns made
        // in this scope; a narrower request must never export a broader history.
        let past = turns.filter { $0.scope == scope }
        let carry: RecallConstraints?
        switch turns.last?.scope {
        case .all, .kind: carry = turns.last?.context
        default: carry = nil
        }
        pending = q
        job = Task {
            defer { if token == sequence { job = nil; pending = nil } }
            do {
                let search = Task.detached(priority: .userInitiated) {
                    let now = Date()
                    let calendar = Calendar.current
                    let sources = cache.sources(for: snapshot, now: now, calendar: calendar, scope: scope)
                    var context = past
                    // A spoken correction can arrive while the very first answer
                    // is pending. Carry filters only, never invent an answer or
                    // pass cancelled prompts / cross-scope excerpts to a model.
                    var filters: RecallConstraints?
                    if let correction {
                        filters = RecallSearch(correction, sources: sources, previous: past, focus: snapshot.focus, scope: scope,
                                               now: now, calendar: calendar, semantic: false).context
                    } else if past.isEmpty, case .kind(let kind) = scope, var carried = carry, carried.selectedID == nil {
                        carried.kinds = [kind]
                        if kind != .task { carried.state = nil }
                        filters = carried
                    }
                    if let filters, filters.valid {
                        context = [.init(question: "", answer: "", evidence: [], dependencies: [],
                                         provider: "", context: filters, scope: scope)]
                    }
                    return RecallSearch(q, sources: sources, previous: context, focus: snapshot.focus, scope: scope,
                                        now: now, calendar: calendar)
                }
                let result = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
                try Task.checkCancellation()
                var dependencies = result.dependencies
                var origin = "本机查阅"
                let output: String
                switch (service, result.exact) {
                #if os(macOS) && !NEVEN_STANDALONE && !BRACKET_PUBLIC_CN
                case (.chatGPT, _):
                    // Give GPT the actual question even when local lookup produced
                    // a canned answer. Keep scope and record revision checks local.
                    let current = corpus()
                    let recent = past.suffix(4).filter { turn in turn.dependencies.allSatisfy { current.stillIncludes($0, in: scope) } }
                    var seen = Set(dependencies.map(\.id))
                    dependencies += recent.flatMap(\.dependencies).filter { seen.insert($0.id).inserted }
                    let checked = dependencies
                    let prompt = RecallChatGPT.prompt(for: result, prior: recent)
                    output = try await RecallChatGPT.answer(prompt) { [weak self] in
                        guard self?.sequence == token, !Task.isCancelled else { return false }
                        let live = corpus()
                        return checked.allSatisfy { live.stillIncludes($0, in: scope) }
                    }
                    origin = service.label
                #endif
                case (_, let exact?):
                    output = exact
                case (.api(let service), nil):
                    guard CaptureModelPreferences.workspaceConfig == service else { throw CaptureModelService.Failure.changed }
                    let current = corpus()
                    guard result.dependencies.allSatisfy({ current.stillIncludes($0, in: scope) }) else {
                        error = "记录刚刚发生了变化，请重新提问。"
                        reply(nil)
                        return
                    }
                    output = try await CaptureModelService.complete(service, system: RecallSearch.instructions,
                        prompt: result.prompt(local: false), stillAuthorized: { CaptureModelPreferences.workspaceConfig == service })
                    guard CaptureModelPreferences.workspaceConfig == service else { throw CaptureModelService.Failure.changed }
                    origin = service.recipientName
                case (.device, nil):
                    if let text = await InsightSynthesis.localSummary(result.prompt(local: true), instructions: RecallSearch.instructions) {
                        output = text
                        origin = "本机智能"
                    } else {
                        output = result.fallback
                        origin = "本机检索"
                    }
                }
                try Task.checkCancellation()
                guard token == sequence else { return }
                let live = corpus()
                guard dependencies.allSatisfy({ live.stillIncludes($0, in: scope) }) else {
                    error = "相关记录有更新，请重新提问。"
                    reply(nil)
                    return
                }
                let cited = RecallCitation(output, candidates: result.evidence)
                turns.append(.init(question: q, answer: cited.answer, evidence: cited.ordered,
                                   dependencies: dependencies, provider: origin, context: result.context, scope: scope))
                if turns.count > 16 { turns.removeFirst() }
                reply(cited.answer)
            } catch {
                guard !Task.isCancelled, token == sequence else { return }
                self.error = "回答未完成。请检查 AI 服务，或重新进入对话选择本机处理。"
                #if os(macOS) && !NEVEN_STANDALONE && !BRACKET_PUBLIC_CN
                if case .chatGPT = service {
                    self.error = ((error as? RecallChatGPT.Failure) ?? .response).errorDescription
                }
                #endif
                if draft.isEmpty { draft = q }
                reply(nil)
            }
        }
    }
}

struct RecallPanel: View {
    let launch: RecallLaunch
    let corpus: @MainActor () -> RecallCorpus
    let open: (RecallSource) -> Void
    let close: () -> Void
    var pageTools: (() -> Void)? = nil
    @StateObject private var chat = RecallConversation()
    @StateObject private var voice = RecallVoice()
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var chosenScope: RecallScope?
    @State private var reference: RecallSource?
    @State private var consent: RecallResponder = .device
    @State private var hasChatGPT = false
    @State private var started = false
    @State private var ready = false
    @State private var stale = false

    private var onAir: Bool { voice.phase != .off }
    private var scope: RecallScope { chosenScope ?? launch.initialScope }
    private var pageName: String { launch.pageTitle ?? "当前列表" }
    private var scopeTitle: String { scope.label(page: pageName) }

    private var scopeDetail: String {
        switch scope {
        case .all: "笔记、任务、收藏和日记 · 只读"
        case .page: "仅查找当前列表的" + (launch.kind?.rawValue ?? "记录")
        case .selection: "仅查找当前这条" + (launch.kind?.rawValue ?? "记录")
        case .kind(let kind): "仅查找" + kind.rawValue
        }
    }

    private var examples: [String] {
        switch scope {
        case .all:
            ["最近有哪些值得回顾的记录？", "还有哪些任务没完成？", "昨天的日记里提到了什么？"]
        case .selection:
            ["帮我总结一下这条记录"]
        case .page:
            switch launch.kind {
            case .task:
                ["还有哪些任务没完成？", "这里有多少条记录？"]
            case .note:
                ["总结一下本页的要点", "有多少条笔记？"]
            case .bookmark:
                ["总结一下本页的要点", "有多少条收藏？"]
            default:
                ["总结一下本页的要点", "这里有多少条记录？"]
            }
        case .kind: []
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AIEyes(size: 24, thinking: chat.pending != nil, completion: chat.turns.last?.id.uuidString)
                Menu {
                    if launch.selectedID != nil {
                        Button("当前记录") { switchScope(.selection) }
                    }
                    if let title = launch.pageTitle {
                        Button(title) { switchScope(.page) }
                    }
                    Button("全部记录") { switchScope(.all) }
                    Divider()
                    ForEach(RecallSource.Kind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { switchScope(.kind(kind)) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: scopeTitle).font(.headline).lineLimit(1).truncationMode(.middle)
                        NevenActionIcon.down.image(12)
                    }.frame(minHeight: 44)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .accessibilityLabel(scopeTitle)
                    .accessibilityIdentifier("recallScope")
                Spacer(minLength: 0)
                if let pageTools, !onAir {
                    Button("本页工具") { finish(); pageTools() }.font(.callout.weight(.medium))
                        .foregroundStyle(Color.accentColor).frame(minHeight: 44).layoutPriority(1).accessibilityIdentifier("recallPageTools")
                }
                Button { finish(); close() } label: {
                    NevenActionIcon.close.image(16).padding(9).background(.quaternary, in: Circle()).frame(width: 44, height: 44)
                }.accessibilityLabel("关闭对话").keyboardShortcut(.cancelAction)
            }.buttonStyle(.plain).padding(.horizontal, 18).padding(.vertical, 8)
            Divider()
            if !ready {
                choice(CaptureModelPreferences.workspaceConfig)
            } else {
                conversation
                if stale { Text("这条原文已变更，请重新提问。").font(.caption).foregroundStyle(.secondary) }
                if let issue = voice.issue ?? chat.error {
                    Text(issue).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 16)
                }
                if onAir { voiceBar } else { composer }
                Text(consent.label + (onAir ? " · 不保存录音" : " · 关闭后清空对话"))
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 12)
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 520, maxWidth: 840, minHeight: 400, idealHeight: 570, maxHeight: 940)
        .background(SuishouTheme.paper)
        #else
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(PhonePalette.surface)
        #endif
        .onAppear {
            guard !started else { return }
            started = true
            #if os(macOS) && !NEVEN_STANDALONE && !BRACKET_PUBLIC_CN
            hasChatGPT = RecallChatGPT.available
            #endif
            if !hasChatGPT && CaptureModelPreferences.workspaceConfig == nil { begin(.device) }
        }
        .sheet(item: $reference) { item in
            referencePreview(item)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background || (phase == .inactive && voice.phase != .preparing) { finish() }
        }
        .onDisappear { finish() }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if voice.phase != .preparing { finish() }
        }
        #endif
    }

    // Keep this panel and its draft in memory while checking a citation.
    // Only opening the full editor or dismissing the conversation leaves it.
    private func referencePreview(_ item: RecallSource) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button { reference = nil } label: { Text("返回对话").frame(minHeight: 44).contentShape(Rectangle()) }
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("recallPreviewBack")
                Spacer()
                Button {
                    guard corpus().stillContains(item) else { reference = nil; stale = true; return }
                    reference = nil
                    finish()
                    open(item)
                } label: { Text("打开原文").frame(minHeight: 44).contentShape(Rectangle()) }
                    .accessibilityIdentifier("recallPreviewOpen")
            }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
                .padding(.horizontal, 18).frame(minHeight: 52)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: item.caption).font(.callout).foregroundStyle(.secondary)
                    let text = item.title + item.detail
                    if text.utf8.count < 32_768 {
                        AIResponseMarkdown(text).equatable()
                    } else {
                        Text(verbatim: text).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            }
        }
        #if os(macOS)
        .frame(minWidth: 400, idealWidth: 490, minHeight: 340, idealHeight: 460)
        .background(SuishouTheme.paper)
        #else
        .presentationBackground(PhonePalette.surface)
        #endif
    }

    private func choice(_ service: CaptureModelConfig?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("这次对话用什么回答？").font(.title3.bold())
                Text(scopeDetail + "。选用在线服务时，会向该服务发送提问、相关对话和所选范围内查到的内容。范围包含日记时，可能发送日记摘录。").foregroundStyle(.secondary)
                Text("语音在本机转文字，不保存录音。此选择仅用于本次对话。").font(.callout).foregroundStyle(.secondary)
                #if os(macOS) && !NEVEN_STANDALONE && !BRACKET_PUBLIC_CN
                if hasChatGPT {
                    Button { begin(.chatGPT) } label: {
                        VStack(spacing: 3) {
                            Text("本次使用 ChatGPT").font(.headline)
                            Text("通过本机登录连接 OpenAI · 使用 Codex 额度").font(.caption)
                        }.frame(maxWidth: .infinity, minHeight: 48)
                    }.buttonStyle(.bordered).accessibilityIdentifier("recallChatGPT")
                }
                #endif
                if let service {
                    Button { begin(.api(service)) } label: {
                        Text("本次允许使用 " + service.recipientName).frame(maxWidth: .infinity, minHeight: 36)
                    }.buttonStyle(.borderedProminent)
                }
                Button { begin(.device) } label: { Text("仅在本机处理").frame(maxWidth: .infinity, minHeight: 36) }
                    .buttonStyle(.bordered)
            }.frame(maxWidth: 460).padding(24)
        }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if chat.turns.isEmpty && chat.pending == nil {
                        Text(onAir ? "可以直接说，也可以在回答时打断我。" : "问问过去记下的事，或接着追问。")
                            .font(.headline).padding(.top, 8)
                        Text(scopeDetail)
                            .font(.callout).foregroundStyle(.secondary)
                        if !onAir {
                            ForEach(examples, id: \.self) { example in
                                Button { ask(example) } label: {
                                    HStack {
                                        NevenActionIcon.message.image(16)
                                        Text(example).multilineTextAlignment(.leading)
                                        Spacer()
                                        NevenActionIcon.forward.image(12)
                                    }.padding(13).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    let timeline = chat.turns
                    ForEach(Array(timeline.enumerated()), id: \.element.id) { index, turn in
                        if index > 0 && timeline[index - 1].scope != turn.scope {
                            scopeLabel(turn.scope)
                        }
                        bubble(turn.question)
                        AIResponseMarkdown(turn.answer).equatable()
                        if turn.evidence.isEmpty {
                            Text(turn.provider).font(.caption).foregroundStyle(.secondary)
                        } else {
                            DisclosureGroup("\(turn.provider) · 参考原文（\(turn.evidence.count)）") {
                                ForEach(Array(turn.evidence.enumerated()), id: \.offset) { index, item in
                                    Button {
                                        guard corpus().stillContains(item) else { stale = true; return }
                                        focused = false
                                        if onAir {
                                            // Leave a submitted question running as text, without
                                            // recording or starting playback behind the preview.
                                            voice.onInterrupt = nil
                                            voice.stop()
                                        }
                                        stale = false
                                        reference = item
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text("[\(index + 1)] " + item.caption).font(.caption).foregroundStyle(.secondary)
                                                Text(verbatim: item.title).font(.callout).lineLimit(2)
                                            }
                                            Spacer()
                                            NevenActionIcon.forward.image(12)
                                        }.frame(minHeight: 44).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityIdentifier("recallSource-\(index)")
                                }
                            }.font(.caption)
                        }
                    }
                    if let last = chat.turns.last, last.scope != scope { scopeLabel(scope) }
                    if let question = chat.pending {
                        bubble(question)
                        ProgressView(consent.progressText).controlSize(.small)
                    }
                    Color.clear.frame(height: 1).id("last")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: chat.pending) { _, _ in proxy.scrollTo("last", anchor: .bottom) }
            .onChange(of: scope) { _, _ in proxy.scrollTo("last", anchor: .bottom) }
        }
    }

    private func scopeLabel(_ range: RecallScope) -> some View {
        HStack {
            Rectangle().fill(.quaternary).frame(height: 1)
            Text(verbatim: range.label(page: pageName)).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Rectangle().fill(.quaternary).frame(height: 1)
        }
    }

    private func bubble(_ text: String) -> some View {
        Text(verbatim: text).textSelection(.enabled).padding(11)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var composer: some View {
        HStack(spacing: 4) {
            Button { startVoice() } label: {
                NevenActionIcon.microphone.image(20).frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("开启连续语音对话").disabled(chat.pending != nil).accessibilityIdentifier("recallMic")
            TextField("提问或追问…", text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain).focused($focused).lineLimit(1...5).accessibilityIdentifier("recallInput")
            if chat.pending != nil {
                Button("停止") { chat.cancel() }.frame(width: 46, height: 44)
            } else {
                Button { ask(chat.draft); chat.draft = "" } label: {
                    NevenActionIcon.send.image(18).foregroundStyle(.white).frame(width: 34, height: 34)
                        .background(Color.accentColor, in: Circle()).frame(width: 44, height: 44)
                }.keyboardShortcut(.return, modifiers: .command).disabled(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("发送问题").accessibilityIdentifier("recallSend")
            }
        }.buttonStyle(.plain).padding(5)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 25)).padding(14)
    }

    private var voiceLabel: String {
        switch voice.phase {
        case .off: "已结束"
        case .preparing: "正在准备麦克风…"
        case .waiting: "正在思考 · 说话可打断"
        case .speaking: "正在回答 · 说话可打断"
        case .listening: voice.partial.isEmpty ? (voice.inputHint ?? "正在听 · 停顿后提问") : voice.partial
        }
    }

    private var voiceBar: some View {
        HStack(spacing: 10) {
            Button {
                if voice.phase == .listening { voice.submit() } else { voice.interrupt() }
            } label: {
                HStack(spacing: 10) {
                    RecallSoundBars(voice: voice)
                    Text(verbatim: voiceLabel).multilineTextAlignment(.leading).lineLimit(4).truncationMode(.head)
                    Spacer(minLength: 0)
                }.frame(minHeight: 46).contentShape(Rectangle())
            }.disabled(voice.phase == .preparing || (voice.phase == .listening && voice.partial.isEmpty))
                .accessibilityHint("点按打断回答，或立即提交已说完的问题")
            Button { voice.stop() } label: {
                NevenActionIcon.stop.image(16).foregroundStyle(.white).frame(width: 36, height: 36)
                    .background(Color.red, in: Circle()).frame(width: 44, height: 44)
            }.accessibilityLabel("结束语音，保留本次对话").accessibilityIdentifier("recallStop")
        }.buttonStyle(.plain).padding(.leading, 16).padding(6)
            .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 24)).padding(14)
    }

    private func begin(_ config: RecallResponder) {
        consent = config
        ready = true
        if launch.voice { startVoice() } else { focused = true }
    }

    private func startVoice() {
        focused = false
        connectVoice(to: scope)
        voice.start()
    }

    private func connectVoice(to selection: RecallScope) {
        let session = chat
        let provider = consent
        let data = corpus
        voice.onInterrupt = { [weak session] in session?.interrupt() }
        voice.onQuestion = { [weak session, weak voice] text in
            session?.ask(text, service: provider, scope: selection, corpus: data) { [weak voice] answer in
                if let answer { voice?.answer(answer) } else { voice?.stop() }
            }
        }
    }

    private func ask(_ question: String) {
        focused = false
        stale = false
        chat.ask(question, service: consent, scope: scope, corpus: corpus) { _ in }
    }

    private func switchScope(_ kind: RecallScope) {
        guard scope != kind else { return }
        // A scope change affects the next question. Do not tear down the audio
        // session or throw away the first syllables of an in-progress question.
        if onAir { voice.interrupt() }
        chat.cancel()
        chosenScope = kind
        stale = false
        if onAir { connectVoice(to: kind) }
    }

    private func finish() {
        voice.stop()
        voice.onQuestion = nil
        voice.onInterrupt = nil
        chat.finish()
    }
}

private struct RecallSoundBars: View {
    let voice: RecallVoice
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        // Refresh just this glyph, never the conversation transcript.
        TimelineView(.periodic(from: .now, by: reduced ? 0.25 : 1.0 / 15)) { _ in
            let level = voice.inputLevel
            NevenActionIcon.waveform.image(22).foregroundStyle(Color.accentColor)
                .scaleEffect(y: reduced ? 1 : 0.26 + 0.9 * level)
                .opacity(0.44 + 0.56 * Double(level))
        }.frame(width: 24, height: 26).accessibilityHidden(true)
    }
}

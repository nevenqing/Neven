import AppKit
import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

/// Bindings are local to this Mac. A time filter (e.g. 今天) is never a routing key.
struct CodexTaskRequest: Identifiable {
    let id = UUID()
    let connectionID: UUID
    let record: Capture
    let topic: String?
    let categoryName: String
    let prior: CodexDestination?
    let existing: CodexTaskReceipt?
    var target: AITaskTarget = .codex
    var needsReconfirmation = false
    var isDrop = false
    var extra: [Capture] = []
    var droppedDestination: CodexDestination?

    /// Only a command can use a saved binding without choosing a conversation.
    var directDestination: CodexDestination? {
        guard !isDrop, !needsReconfirmation, existing == nil, record.attachment == nil else { return nil }
        return prior
    }

    var suggestedDestination: CodexDestination? { droppedDestination ?? prior ?? existing?.destination }

    var revealReceipt: CodexTaskReceipt? {
        guard let existing, existing.phase != .failed, existing.phase != .interrupted else { return nil }
        return existing
    }

    var attachmentNames: [String] {
        switch record.attachment {
        case .files(let urls): urls.map(\.lastPathComponent)
        case .image: ["图片"]
        case nil: []
        }
    }

    // A drop is all-or-nothing, including when it went through "more conversations".
    // Explicit menu commands still allow the user to select individual files.
    func prompt(including selection: Set<Int>, staging: URL? = nil, collect: (([String]) -> Void)? = nil) throws -> String {
        if isDrop, record.feishuMedia?.items.contains(where: \.needsDownload) == true || record.attachment?.count == 0 {
            throw CodexTransferError.missingFile
        }
        let indexes = isDrop ? Set(0..<(record.attachment?.count ?? 0)) : selection
        var lines: [String]
        switch record.category {
        case .idea, .memo: lines = [record.unifiedNoteText]
        case .collection:
            lines = [record.text]
            for part in [record.collectionNote, record.noteMarkdown].compactMap({ $0 }) where !part.isEmpty && !lines.contains(part) {
                lines.append(part)
            }
        case .task:
            lines = [TaskClipboard.text(for: record) ?? record.taskDisplayTitle]
        }
        if let link = record.link?.absoluteString, !lines.contains(where: { $0.contains(link) }) { lines.append(link) }
        if !indexes.isEmpty {
            var paths = [String]()
            switch record.attachment {
            case .files(let urls):
                for index in indexes.sorted() {
                    guard urls.indices.contains(index), urls[index].isFileURL,
                          (try? urls[index].resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                          FileManager.default.isReadableFile(atPath: urls[index].path) else { throw CodexTransferError.missingFile }
                    if let staging {
                        let source = urls[index].resolvingSymlinksInPath()
                        let copy = staging.appendingPathComponent(String(index) + "-" + source.lastPathComponent)
                        try FileManager.default.copyItem(at: source, to: copy)
                        paths.append(copy.path)
                    } else { paths.append(urls[index].path) }
                }
            case .image(let data):
                guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                      let type = CGImageSourceGetType(image),
                      let ext = UTType(type as String)?.preferredFilenameExtension else { throw CodexTransferError.missingFile }
                let directory = staging ?? FileManager.default.temporaryDirectory.appendingPathComponent("Neven-Codex", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                let file = directory.appendingPathComponent(name).appendingPathExtension(ext)
                try data.write(to: file, options: .atomic)
                paths.append(file.path)
            case nil: throw CodexTransferError.missingFile
            }
            if let collect { collect(paths) } else { lines.append((isDrop ? "本机附件\n" : "所选本机附件\n") + paths.joined(separator: "\n")) }
        }
        return lines.joined(separator: "\n\n")
    }
}

@MainActor
final class CodexTaskHandoff: ObservableObject {
    @Published var request: CodexTaskRequest?
    @Published var errorMessage: String?
    @Published private var history: [UUID: CodexTaskReceipt] = [:]
    @Published private(set) var client: CodexTaskExecutor?
    private var destinations: [String: CodexDestination] = [:]
    private var historyLoaded = false
    private var connectionID = UUID()
    private let destinationsKey = "tasks.codex.destinations.v1"
    private let receiptsKey = "tasks.codex.receipts.v1"
    private let defaults: UserDefaults
    private let preferredClient: CodexTaskExecutor?
    @Published private(set) var target: AITaskTarget?
    @Published private(set) var runs: [UUID: BuddyRun] = [:]
    private var jobs: [UUID: Task<Void, Never>] = [:]
    var isEnabled: Bool { target != nil }
    var receipts: [UUID: CodexTaskReceipt] { client != nil ? history : [:] }
    private let openURL: (URL) -> Bool
    private var inFlight: Set<UUID> = []
    private var submissions: [UUID: Task<CodexTaskReceipt, Error>] = [:]

    init(defaults: UserDefaults = .standard, client: CodexTaskExecutor? = CodexTaskClient.configured(),
         openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.defaults = defaults
        preferredClient = client
        self.openURL = openURL
        let selected = AITaskTarget.selected(in: defaults)
        select(selected == .codex && client == nil ? nil : selected)
    }

    func setEnabled(_ enabled: Bool) {
        select(enabled ? .codex : nil)
    }

    func select(_ selection: AITaskTarget?) {
        let next = WorkspaceConfiguration.current.allowsPersonalConnections ? selection : nil
        guard next != target else { return }
        draft = nil
        parked.removeAll()
        target = next
        let connect = next == .codex
        connectionID = UUID()
        request = nil
        errorMessage = nil
        if !connect { for submission in submissions.values { submission.cancel() } }
        client = connect ? (preferredClient ?? CodexTaskClient()) : nil
        // History stays private when disconnected. Keep it in memory for late
        // acknowledgements and never reload a still-pending send as a failure.
        guard connect, !historyLoaded else { return }
        historyLoaded = true
        destinations = defaults.data(forKey: destinationsKey).flatMap {
            try? JSONDecoder().decode([String: CodexDestination].self, from: $0)
        } ?? [:]
        let saved = defaults.data(forKey: receiptsKey).flatMap {
            try? JSONDecoder().decode([UUID: CodexTaskReceipt].self, from: $0)
        } ?? [:]
        history = saved.mapValues(\.restored)
    }

    private func topic(of record: Capture, in classifications: InboxClassificationStore) -> String? {
        classifications.selectedTopic(in: record.category, selection: classifications.topicID(for: record))
    }

    func preview(_ record: Capture, classifications: InboxClassificationStore) -> CodexTaskRequest? {
        guard let target, record.category != .task || (!record.completed && record.archivedTaskStatus == nil),
              request == nil, !inFlight.contains(record.id) else { return nil }
        let topic = topic(of: record, in: classifications)
        let name = topic.map { classifications.title(in: record.category, selection: $0) } ?? "未分类"
        return CodexTaskRequest(connectionID: connectionID, record: record, topic: topic, categoryName: name,
                                prior: target == .codex && record.category == .task ? topic.flatMap { destinations[$0] } : nil,
                                existing: receipts[record.id], target: target)
    }

    func send(_ record: Capture, classifications: InboxClassificationStore, configure: Bool = false) {
        guard let action = preview(record, classifications: classifications) else { return }
        if configure || action.target != .codex { request = action } else { route(action) }
    }

    struct Draft: Identifiable {
        let id = UUID()
        let action: CodexTaskRequest
        let destination: CodexDestination?
        var ids: Set<UUID> = []
        var text = ""
        var files: [String] = []
        var prompt: String {
            let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return files.isEmpty ? body : body + "\n\n本机附件\n" + files.joined(separator: "\n")
        }
        var title: String { destination?.title ?? action.target.name }
    }

    @Published var draft: Draft?
    @Published var minimized = false
    @Published private(set) var inserting = false
    private var parked: [Draft] = []

    /// Drops can edit a draft only. A thread lookup never grants permission to submit.
    @discardableResult
    func drop(_ expected: CodexTaskRequest, into destination: CodexDestination? = nil,
              store: CaptureStore, classifications: InboxClassificationStore,
              additional: Set<UUID> = []) -> Bool {
        guard expected.connectionID == connectionID, expected.target == target, !inserting,
              let fresh = store.records.first(where: { $0.id == expected.record.id }),
              var action = preview(fresh, classifications: classifications) else { return false }
        action.isDrop = true
        action.droppedDestination = destination
        action.extra = store.records.filter { additional.contains($0.id) && $0.id != fresh.id && $0.category == .idea }
        guard additional.subtracting([fresh.id]).count == action.extra.count else { return false }
        if action.target == .codex {
            guard let destination else { request = action; return true }
            guard destination.projectID != BuddyDesktop.marker,
                  destination.threadID == nil || (destination.threadURL != nil && destination.directory.hasPrefix("/")) else { return false }
        } else if action.target == .workBuddy {
            guard destination == nil || destination?.projectID == BuddyDesktop.marker else { return false }
        } else if destination != nil { return false }
        stage(action, destination: destination)
        return true
    }

    private func stage(_ action: CodexTaskRequest, destination: CodexDestination?) {
        guard action.connectionID == connectionID, !inserting else { return }
        func same(_ item: Draft) -> Bool {
            guard item.action.target == action.target else { return false }
            if let dest = item.destination, let destination {
                return dest.threadID == nil ? dest.matches(destination) : dest.threadID == destination.threadID
            }
            return item.destination == destination
        }
        var next = draft.flatMap { same($0) ? $0 : nil } ?? parked.first(where: same)
            ?? Draft(action: action, destination: destination)
        let initial = next.ids.isEmpty
        do {
            for record in [action.record] + action.extra where next.ids.insert(record.id).inserted {
                var part = CodexTaskRequest(connectionID: connectionID, record: record, topic: nil,
                    categoryName: "", prior: nil, existing: nil, target: action.target)
                part.isDrop = true
                var files: [String] = []
                let content = try part.prompt(including: [], collect: { files = $0 })
                next.text += (next.text.isEmpty ? "" : "\n\n") + content
                for file in files where !next.files.contains(file) { next.files.append(file) }
            }
        } catch { errorMessage = error.localizedDescription; return }
        if let old = draft, !same(old) { parked.append(old) }
        parked.removeAll(where: same)
        draft = next
        minimized = false
        // Never probe a real desktop app from an injected/offline executor.
        guard initial, let destination, defaults === UserDefaults.standard,
              action.target == .workBuddy || (action.target == .codex && destination.threadID != nil),
              AXIsProcessTrusted() else { return }
        inserting = true
        let snapshot = next
        Task {
            defer { inserting = false }
            do {
                try await BuddyDesktop.prefill(snapshot.prompt, to: destination) {
                    self.connectionID == action.connectionID && self.draft?.id == snapshot.id
                }
                guard self.draft?.id == snapshot.id else { return }
                discardDraft()
            } catch {
                guard self.draft?.id == snapshot.id else { return }
                minimized = false
                let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                if front == (action.target == .codex ? "com.openai.codex" : "com.tencent.workbuddy.mac") {
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
        }
    }

    var otherDrafts: [Draft] { parked }
    func restoreDraft(_ item: Draft) {
        guard !inserting, let index = parked.firstIndex(where: { $0.id == item.id }) else { return }
        let restored = parked.remove(at: index)
        if let draft { parked.append(draft) }
        draft = restored
        minimized = false
    }

    func discardDraft() {
        draft = parked.popLast()
        minimized = draft != nil
    }

    func finishDraft() {
        guard let item = draft, !inserting, item.action.connectionID == connectionID,
              target == item.action.target, AITaskTarget.selected(in: defaults) == target,
              !item.prompt.isEmpty else { return }
        guard item.files.allSatisfy({ FileManager.default.isReadableFile(atPath: $0) }) else {
            errorMessage = CodexTransferError.missingFile.localizedDescription
            return
        }
        if item.action.target == .codex, let destination = item.destination {
            if destination.threadID != nil {
                guard !inFlight.contains(item.action.record.id) else { return }
                submit(item.action, destination: destination, files: [], remember: false, edited: item)
                discardDraft()
                return
            }
            do {
                guard openURL(try destination.draftURL(item.prompt)) else { throw CodexTransferError.cannotOpen }
                discardDraft()
            } catch { errorMessage = error.localizedDescription }
            return
        }
        let apps = AIInstallations.scan()
        var url = item.action.target == .doubaoWork ? apps.doubao : apps.workBuddy
        if item.action.target == .workBuddy, let destination = item.destination {
            if let thread = destination.threadID {
                guard BuddyDesktop.recent()?.contains(where: { $0.threadID == thread && $0.title == destination.title }) == true else {
                    errorMessage = "对话已变化，草稿已保留。"
                    return
                }
                url = URL(string: "workbuddy://chat/" + thread)
            } else { url = URL(string: "workbuddy://home") }
        }
        guard let url, TaskClipboard.writeText(item.prompt, to: .general), openURL(url) else {
            errorMessage = "无法复制并打开应用，草稿已保留。"
            return
        }
        minimized = true
    }

    private func route(_ action: CodexTaskRequest) {
        if let existing = action.revealReceipt {
            reveal(existing)
        } else if let prior = action.directDestination {
            stage(action, destination: prior)
        } else {
            request = action
        }
    }

    func confirm(_ action: CodexTaskRequest, store: CaptureStore, classifications: InboxClassificationStore,
                 destination: CodexDestination, files: Set<Int>, remember: Bool) {
        guard target == .codex, action.target == .codex, request?.id == action.id else { return }
        request = nil
        guard let fresh = store.records.first(where: { $0.id == action.record.id }), fresh == action.record,
              let current = preview(fresh, classifications: classifications),
              current.topic == action.topic, current.prior == action.prior,
              current.existing == action.existing else {
            errorMessage = "这条任务刚有变化，请核对后重新选择。"
            return
        }
        if action.isDrop {
            guard action.extra.allSatisfy({ store.records.contains($0) }) else {
                errorMessage = "引用内容已更新，请重新拖动。"
                return
            }
            stage(action, destination: destination)
            return
        }
        submit(action, destination: destination, files: files, remember: remember)
    }

    func forget(_ action: CodexTaskRequest) {
        guard isEnabled, action.connectionID == connectionID, let topic = action.topic else { return }
        destinations.removeValue(forKey: topic)
        defaults.set(try? JSONEncoder().encode(destinations), forKey: destinationsKey)
        request = nil
    }

    func reveal(_ receipt: CodexTaskReceipt) {
        guard target == .codex else { return }
        guard let url = receipt.destination.threadURL, openURL(url) else {
            errorMessage = CodexTransferError.cannotOpen.localizedDescription
            return
        }
    }

    struct BuddyRun {
        let folder: URL
        var result: String?
        var failed = false
    }

    func stopBuddy(_ id: UUID) { jobs[id]?.cancel() }

    func confirmExternal(_ action: CodexTaskRequest, store: CaptureStore, folder: URL?,
                         installations: AIInstallations, board: NSPasteboard = .general,
                         client: WorkBuddyClient = WorkBuddyClient()) {
        guard action.target != .codex, target == action.target, request?.id == action.id,
              action.connectionID == connectionID, AITaskTarget.selected(in: defaults) == action.target else { return }
        request = nil
        let id = action.record.id
        guard let current = store.records.first(where: { $0.id == id }), current == action.record,
              current.category == .task, !current.completed, current.archivedTaskStatus == nil, !inFlight.contains(id) else {
            errorMessage = "任务有更新，请核对后再试。"
            return
        }
        do {
            var all = action
            all.isDrop = true
            if action.target.opensDraft {
                let text = try all.prompt(including: [])
                let prompt = action.target == .workBuddyApp
                    ? NowDotAccess.handoff(text, task:id, client:.buddy, defaults:defaults) : text
                let app = action.target == .workBuddyApp ? installations.workBuddy : installations.doubao
                guard let app else { errorMessage = "找不到\(action.target.name)，请重新检查安装。"; return }
                guard TaskClipboard.writeText(prompt, to: board) else { errorMessage = "无法复制任务。"; return }
                if !openURL(app) { errorMessage = "已复制任务，无法打开\(action.target.name)。请手动粘贴。" }
                return
            }
            guard installations.buddyCommand != nil else { throw WorkBuddyClient.Failure.missing }
            let directory: URL
            if let folder {
                directory = folder
            } else {
                directory = URL.applicationSupportDirectory.appendingPathComponent("SuishouInbox/WorkBuddy/\(id.uuidString)")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }
            inFlight.insert(id)
            runs[id] = BuddyRun(folder: directory)
            jobs[id] = Task {
                defer { jobs[id] = nil; inFlight.remove(id) }
                do {
                    let fm = FileManager.default
                    let staging = all.record.attachment == nil ? nil : fm.temporaryDirectory.appendingPathComponent("buddy-files-" + UUID().uuidString)
                    defer { if let staging { try? fm.removeItem(at: staging) } }
                    if let staging {
                        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    }
                    let text = try all.prompt(including: [], staging: staging)
                    let prompt = NowDotAccess.handoff(text, task:id, client:.buddy, defaults:defaults)
                    let access = NowDotAccess.load(.buddy, defaults:defaults)
                    let config = access.flatMap { $0.results ? NowDotRegistration().buddyJSON($0.secret) : nil }
                    try Task.checkCancellation()
                    let result = try await client.execute(prompt, directory: directory, attachmentFolder: staging,
                                                          resultConnector:config)
                    runs[id]?.result = result
                } catch {
                    runs[id]?.failed = true
                    runs[id]?.result = error is CancellationError ? "已停止等待，请核对工作目录中的改动。" :
                        (error as? WorkBuddyClient.Failure)?.localizedDescription ?? "无法运行 WorkBuddy，请检查所选工作目录和安装。"
                }
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "无法准备任务，请检查附件与工作目录。"
        }
    }

    private func saveReceipts() {
        // Retain routing and IDs only. Never store another copy of the task or prompt.
        defaults.set(try? JSONEncoder().encode(history), forKey: receiptsKey)
    }

    private func submit(_ action: CodexTaskRequest, destination: CodexDestination, files: Set<Int>, remember: Bool, edited: Draft? = nil) {
        let id = action.record.id
        guard let client, action.connectionID == connectionID, inFlight.insert(id).inserted else { return }
        let receipt = CodexTaskReceipt(destination: destination)
        if destination.threadID != nil {
            history[id] = receipt
            saveReceipts()
        }
        Task {
            defer {
                submissions.removeValue(forKey: id)
                inFlight.remove(id)
            }
            do {
                guard action.connectionID == connectionID else { throw CancellationError() }
                let body = try await Task.detached(priority: .userInitiated) {
                    try edited?.prompt ?? action.prompt(including: files)
                }.value
                let prompt = action.record.category == .task && (edited?.ids.count ?? 1) == 1 ? NowDotAccess.handoff(body, task:id, client:.codex, defaults:defaults) : body
                guard action.connectionID == connectionID else { throw CancellationError() }
                if destination.threadID == nil {
                    guard openURL(try destination.draftURL(prompt)) else { throw CodexTransferError.cannotOpen }
                } else {
                    let submission = Task.detached(priority: .userInitiated) { [client] in
                        try Task.checkCancellation()
                        return try client.submit(receipt, prompt: prompt)
                    }
                    submissions[id] = submission
                    let queued = try await submission.value
                    history[id] = queued
                    saveReceipts()
                    guard action.connectionID == connectionID else { return }
                    // Without a running shared server, opening the exact thread
                    // gives the desktop client a chance to consume its local queue.
                    if queued.needsOpen { reveal(queued) }
                }
                if remember, let topic = action.topic {
                    destinations[topic] = destination
                    defaults.set(try? JSONEncoder().encode(destinations), forKey: destinationsKey)
                }
            } catch is CancellationError {
                if destination.threadID != nil {
                    history[id] = action.existing
                    saveReceipts()
                }
            } catch {
                if case CodexTransferError.uncertain = error {
                    var unknown = receipt
                    unknown.phase = .uncertain
                    history[id] = unknown
                } else if destination.threadID != nil {
                    // Only a confirmed refusal is retryable. Preserve the previous
                    // thread when a deliberate second submission fails.
                    var failed = receipt
                    failed.phase = .failed
                    history[id] = action.existing ?? failed
                }
                saveReceipts()
                guard action.connectionID == connectionID else { return }
                if let edited {
                    if draft == nil { draft = edited; minimized = false }
                    else { parked.append(edited) }
                }
                errorMessage = (error as? CodexTransferError)?.localizedDescription ?? "未能交给 Codex，请检查附件与本机应用。"
            }
        }
    }

    func refresh(only ids: Set<UUID>? = nil) async {
        guard let client else { return }
        let connection = connectionID
        let pending = receipts.filter { $0.value.phase.pending && (ids?.contains($0.key) ?? true) }
        guard !pending.isEmpty,
              let updates = try? await Task.detached(priority: .utility, operation: { [client] in
                  try client.check(pending)
              }).value, !Task.isCancelled, connection == connectionID else { return }
        var latest = history
        for (id, receipt) in updates where latest[id] == pending[id] { latest[id] = receipt }
        if history != latest { history = latest; saveReceipts() }
    }
}

struct CodexTaskStatusLine: View {
    @ObservedObject var handoff: CodexTaskHandoff
    let record: Capture
    var retry: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func style(_ receipt: CodexTaskReceipt) -> (title: String, symbol: String?, tint: Color) {
        switch receipt.phase {
        case .sending: ("发送中", "arrow.up.circle", SuishouTheme.workspaceUpcoming)
        case .queued: ("已排队", "clock", SuishouTheme.workspaceSecondaryText)
        case .working: ("处理中", nil, SuishouTheme.workspaceUpcoming)
        case .review: ("待验收", "eye", SuishouTheme.workspaceReview)
        case .failed: receipt.turnID == nil
            ? ("发送失败", "arrow.clockwise", SuishouTheme.overdue)
            : ("处理失败", "exclamationmark.circle", SuishouTheme.overdue)
        case .interrupted: ("已中断", "pause.circle", SuishouTheme.completionUndo)
        case .uncertain: ("待核对", "questionmark.circle", SuishouTheme.completionUndo)
        }
    }

    var body: some View {
        if let run = handoff.runs[record.id] {
            BuddyTaskStatus(run: run) { handoff.stopBuddy(record.id) }
        }
        if let receipt = handoff.receipts[record.id] {
            let value = style(receipt)
            let canRetry = receipt.phase == .failed && receipt.turnID == nil && retry != nil
            let hint = canRetry ? "重新选择 Codex 对话并确认发送" : "打开 Codex 对话「" + receipt.destination.title + "」"
            Button {
                if canRetry { retry?() } else { handoff.reveal(receipt) }
            } label: {
                HStack(spacing: 4) {
                    if let symbol = value.symbol {
                        NevenActionIcon.named(symbol, size: 13).frame(width: 13)
                    } else {
                        AIEyeGlyph(size: 14)
                    }
                    Text("Codex · " + value.title)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .contentTransition(.opacity)
                    if !canRetry {
                        Text("· " + receipt.destination.title)
                            .lineLimit(1).truncationMode(.middle)
                            .fontWeight(.regular)
                            .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(value.tint)
                .padding(.horizontal, 7).frame(height: 20)
                .background(value.tint.opacity(0.09), in: Capsule())
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: receipt.phase)
            }
            .buttonStyle(WorkspaceControlStyle(cornerRadius: 10))
            .disabled(receipt.phase == .sending)
            .help(hint)
            .accessibilityLabel("Codex，" + value.title + "，" + receipt.destination.title)
            .accessibilityHint(hint)
            .accessibilityIdentifier("codexTaskStatus")
            .padding(.bottom, 6)
        }
    }
}

extension View {
    func codexTaskHandoff(_ handoff: CodexTaskHandoff, store: CaptureStore, classifications: InboxClassificationStore,
                          bottomInset: CGFloat = 16,
                          isOpenTask: @escaping (UUID) -> Bool) -> some View {
        modifier(CodexTaskPresentation(handoff: handoff, store: store, classifications: classifications,
                                        bottomInset: bottomInset, isOpenTask: isOpenTask))
    }
}

private struct CodexTaskPresentation: ViewModifier {
    @ObservedObject var handoff: CodexTaskHandoff
    let store: CaptureStore
    let classifications: InboxClassificationStore
    let bottomInset: CGFloat
    let isOpenTask: (UUID) -> Bool
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let pending: Set<UUID> = phase == .active ? Set(handoff.receipts.compactMap { id, receipt in
            receipt.phase.pending && isOpenTask(id) ? id : nil
        }) : []
        content
            .overlay(alignment: .bottomTrailing) {
                // Keep the anchor stationary as the drop target contracts back into the AI button.
                Color.clear.frame(width: 42, height: 42)
                    .allowsHitTesting(false)
                    .popover(item: $handoff.request, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) { request in
                        if request.target != .codex {
                            ExternalTaskPreview(request: request) { folder in
                                handoff.confirmExternal(request, store: store, folder: folder, installations: .scan())
                            }
                        } else if let client = handoff.client {
                            CodexDestinationSheet(request: request, client: client, forget: { handoff.forget(request) }) {
                                handoff.confirm(request, store: store, classifications: classifications,
                                                destination: $0, files: $1, remember: $2)
                            }
                        }
                    }
                    .padding(.trailing, 14).padding(.bottom, bottomInset)
            }
            .alert(handoff.target?.action ?? "任务执行", isPresented: Binding(get: { handoff.errorMessage != nil },
                                                  set: { if !$0 { handoff.errorMessage = nil } })) {
                Button("好") { handoff.errorMessage = nil }
            } message: { Text(handoff.errorMessage ?? "") }
            .task(id: pending) {
                guard !pending.isEmpty else { return }
                // Check immediately on return. After 15 minutes keep polling
                // only running turns, at most once per minute while active.
                var delay = 2
                let start = ContinuousClock.now
                while !Task.isCancelled {
                    let elapsed = start.duration(to: .now)
                    let ids = elapsed < .seconds(900) ? pending : pending.filter {
                        handoff.receipts[$0]?.phase == .working
                    }
                    guard !ids.isEmpty else { return }
                    await handoff.refresh(only: ids)
                    if elapsed >= .seconds(CodexTaskReceipt.trackingLimit) { return }
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    delay = min(60, delay * 2)
                }
            }
    }
}

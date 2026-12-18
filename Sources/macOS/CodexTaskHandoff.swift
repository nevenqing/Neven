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
    var needsReconfirmation = false
    var isDrop = false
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
    func prompt(including selection: Set<Int>) throws -> String {
        if isDrop, record.feishuMedia?.items.contains(where: \.needsDownload) == true || record.attachment?.count == 0 {
            throw CodexTransferError.missingFile
        }
        let indexes = isDrop ? Set(0..<(record.attachment?.count ?? 0)) : selection
        var lines = [record.taskDisplayTitle]
        if let body = record.taskMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
            lines.append(body)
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
                    paths.append(urls[index].path)
                }
            case .image(let data):
                guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                      let type = CGImageSourceGetType(image),
                      let ext = UTType(type as String)?.preferredFilenameExtension else { throw CodexTransferError.missingFile }
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Neven-Codex", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                let file = directory.appendingPathComponent(name).appendingPathExtension(ext)
                try data.write(to: file, options: .atomic)
                paths.append(file.path)
            case nil: throw CodexTransferError.missingFile
            }
            lines.append((isDrop ? "本机附件\n" : "所选本机附件\n") + paths.joined(separator: "\n"))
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
    var isEnabled: Bool { client != nil }
    var receipts: [UUID: CodexTaskReceipt] { isEnabled ? history : [:] }
    private let openURL: (URL) -> Bool
    private var inFlight: Set<UUID> = []
    private var submissions: [UUID: Task<CodexTaskReceipt, Error>] = [:]

    init(defaults: UserDefaults = .standard, client: CodexTaskExecutor? = CodexTaskClient.configured(),
         openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.defaults = defaults
        preferredClient = client
        self.openURL = openURL
        setEnabled(client != nil)
    }

    func setEnabled(_ enabled: Bool) {
        let connect = enabled && WorkspaceConfiguration.current.allowsPersonalConnections
        guard connect != isEnabled else { return }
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
        classifications.selectedTopic(in: .task, selection: classifications.topicID(for: record))
    }

    func preview(_ record: Capture, classifications: InboxClassificationStore) -> CodexTaskRequest? {
        guard isEnabled, record.category == .task, !record.completed, record.archivedTaskStatus == nil,
              request == nil, !inFlight.contains(record.id) else { return nil }
        let topic = topic(of: record, in: classifications)
        let name = topic.map { classifications.title(in: .task, selection: $0) } ?? "未分类"
        return CodexTaskRequest(connectionID: connectionID, record: record, topic: topic, categoryName: name,
                                prior: topic.flatMap { destinations[$0] }, existing: receipts[record.id])
    }

    func send(_ record: Capture, classifications: InboxClassificationStore, configure: Bool = false) {
        guard let action = preview(record, classifications: classifications) else { return }
        if configure { request = action } else { route(action) }
    }

    /// A drop may arrive after an editor flush, a sync or another submission.
    /// Never silently deliver different content or send to a different thread.
    @discardableResult
    func drop(_ expected: CodexTaskRequest, into destination: CodexDestination? = nil,
              store: CaptureStore, classifications: InboxClassificationStore) -> Bool {
        guard expected.connectionID == connectionID,
              let fresh = store.records.first(where: { $0.id == expected.record.id }),
              var action = preview(fresh, classifications: classifications) else { return false }
        action.isDrop = true
        action.droppedDestination = destination
        action.needsReconfirmation = fresh != expected.record || action.topic != expected.topic ||
            action.prior != expected.prior || action.existing != expected.existing
        if let existing = action.revealReceipt {
            reveal(existing)
        } else if let destination, !action.needsReconfirmation {
            // The user picked this particular thread for this task only. Submit
            // revalidates its identity and project before touching the queue.
            guard destination.threadURL != nil, destination.directory.hasPrefix("/") else {
                errorMessage = CodexTransferError.invalidDestination.localizedDescription
                return true
            }
            submit(action, destination: destination, files: [], remember: false)
        } else {
            request = action
        }
        return true
    }

    private func route(_ action: CodexTaskRequest) {
        if let existing = action.revealReceipt {
            reveal(existing)
        } else if let prior = action.directDestination {
            submit(action, destination: prior, files: [], remember: true)
        } else {
            request = action
        }
    }

    func confirm(_ action: CodexTaskRequest, store: CaptureStore, classifications: InboxClassificationStore,
                 destination: CodexDestination, files: Set<Int>, remember: Bool) {
        guard isEnabled, request?.id == action.id else { return }
        request = nil
        guard let fresh = store.records.first(where: { $0.id == action.record.id }), fresh == action.record,
              let current = preview(fresh, classifications: classifications),
              current.topic == action.topic, current.prior == action.prior,
              current.existing == action.existing else {
            errorMessage = "这条任务刚有变化，请核对后重新选择。"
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
        guard isEnabled else { return }
        guard let url = receipt.destination.threadURL, openURL(url) else {
            errorMessage = CodexTransferError.cannotOpen.localizedDescription
            return
        }
    }

    private func saveReceipts() {
        // Retain routing and IDs only. Never store another copy of the task or prompt.
        defaults.set(try? JSONEncoder().encode(history), forKey: receiptsKey)
    }

    private func submit(_ action: CodexTaskRequest, destination: CodexDestination, files: Set<Int>, remember: Bool) {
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
                let prompt = try await Task.detached(priority: .userInitiated) {
                    try action.prompt(including: files)
                }.value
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
                        if let client = handoff.client {
                            CodexDestinationSheet(request: request, client: client, forget: { handoff.forget(request) }) {
                                handoff.confirm(request, store: store, classifications: classifications,
                                                destination: $0, files: $1, remember: $2)
                            }
                        }
                    }
                    .padding(.trailing, 14).padding(.bottom, bottomInset)
            }
            .alert("交给 Codex", isPresented: Binding(get: { handoff.errorMessage != nil },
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

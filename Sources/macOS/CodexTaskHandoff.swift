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
    var target: AITaskTarget = .codex
    var needsReconfirmation = false
    var isDrop = false
    var extra: [Capture] = []
    var droppedDestination: CodexDestination?

    /// Only a command can use a saved binding without choosing a conversation.
    var directDestination: CodexDestination? {
        guard !isDrop, !needsReconfirmation, record.attachment == nil else { return nil }
        return prior
    }

    var suggestedDestination: CodexDestination? { droppedDestination ?? prior }

    var attachmentNames: [String] {
        switch record.attachment {
        case .files(let urls): urls.map(\.lastPathComponent)
        case .image: ["图片"]
        case nil: []
        }
    }

    // A drop is all-or-nothing, including when it went through "more conversations".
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
    @Published private(set) var client: CodexTaskExecutor?
    private var destinations: [String: CodexDestination] = [:]
    private var destinationsLoaded = false
    private var connectionID = UUID()
    private let destinationsKey = "tasks.codex.destinations.v1"
    private let defaults: UserDefaults
    private let preferredClient: CodexTaskExecutor?
    @Published private(set) var target: AITaskTarget?
    var isEnabled: Bool { target != nil }
    private let openURL: (URL) -> Bool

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
        client = connect ? (preferredClient ?? CodexTaskClient()) : nil
        guard connect, !destinationsLoaded else { return }
        destinationsLoaded = true
        destinations = defaults.data(forKey: destinationsKey).flatMap {
            try? JSONDecoder().decode([String: CodexDestination].self, from: $0)
        } ?? [:]
    }

    private func topic(of record: Capture, in classifications: InboxClassificationStore) -> String? {
        classifications.selectedTopic(in: record.category, selection: classifications.topicID(for: record))
    }

    func preview(_ record: Capture, classifications: InboxClassificationStore) -> CodexTaskRequest? {
        guard let target, record.category != .task || (!record.completed && record.archivedTaskStatus == nil),
              request == nil, !inserting else { return nil }
        let topic = topic(of: record, in: classifications)
        let name = topic.map { classifications.title(in: record.category, selection: $0) } ?? "未分类"
        return CodexTaskRequest(connectionID: connectionID, record: record, topic: topic, categoryName: name,
                                prior: target == .codex && record.category == .task ? topic.flatMap { destinations[$0] } : nil,
                                target: target)
    }

    func send(_ record: Capture, classifications: InboxClassificationStore, configure: Bool = false) {
        guard var action = preview(record, classifications: classifications) else { return }
        if action.target != .codex {
            stage(action, destination: action.target == .workBuddy ? BuddyDesktop.newChat : nil)
        } else if !configure, let prior = action.directDestination {
            stage(action, destination: prior)
        } else {
            action.isDrop = true
            request = action
        }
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
                    categoryName: "", prior: nil, target: action.target)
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

    func finishDraft(board: NSPasteboard = .general) {
        guard let item = draft, !inserting, item.action.connectionID == connectionID,
              target == item.action.target, AITaskTarget.selected(in: defaults) == target,
              !item.prompt.isEmpty else { return }
        guard item.files.allSatisfy({ FileManager.default.isReadableFile(atPath: $0) }) else {
            errorMessage = CodexTransferError.missingFile.localizedDescription
            return
        }
        if item.action.target == .codex, let destination = item.destination {
            if destination.threadID != nil {
                guard let url = destination.threadURL, TaskClipboard.writeText(item.prompt, to: board), openURL(url) else {
                    errorMessage = "无法复制并打开对话，草稿已保留。"
                    return
                }
                minimized = true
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
        guard let url, TaskClipboard.writeText(item.prompt, to: board), openURL(url) else {
            errorMessage = "无法复制并打开应用，草稿已保留。"
            return
        }
        minimized = true
    }

    func confirm(_ action: CodexTaskRequest, store: CaptureStore, classifications: InboxClassificationStore,
                 destination: CodexDestination, files: Set<Int>, remember: Bool) {
        guard target == .codex, action.target == .codex, request?.id == action.id else { return }
        request = nil
        guard let fresh = store.records.first(where: { $0.id == action.record.id }), fresh == action.record,
              let current = preview(fresh, classifications: classifications),
              current.topic == action.topic, current.prior == action.prior else {
            errorMessage = "这条记录刚有变化，请核对后重新选择。"
            return
        }
        guard action.extra.allSatisfy({ store.records.contains($0) }) else {
            errorMessage = "引用内容已更新，请重新拖动。"
            return
        }
        if remember, let topic = action.topic, action.record.category == .task {
            destinations[topic] = destination
            defaults.set(try? JSONEncoder().encode(destinations), forKey: destinationsKey)
        }
        stage(action, destination: destination)
    }

    func forget(_ action: CodexTaskRequest) {
        guard isEnabled, action.connectionID == connectionID, let topic = action.topic else { return }
        destinations.removeValue(forKey: topic)
        defaults.set(try? JSONEncoder().encode(destinations), forKey: destinationsKey)
        request = nil
    }

}

extension View {
    func codexTaskHandoff(_ handoff: CodexTaskHandoff, store: CaptureStore, classifications: InboxClassificationStore,
                          bottomInset: CGFloat = 16) -> some View {
        modifier(CodexTaskPresentation(handoff: handoff, store: store, classifications: classifications,
                                        bottomInset: bottomInset))
    }
}

private struct CodexTaskPresentation: ViewModifier {
    @ObservedObject var handoff: CodexTaskHandoff
    let store: CaptureStore
    let classifications: InboxClassificationStore
    let bottomInset: CGFloat
    func body(content: Content) -> some View {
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
            .alert(handoff.target?.action ?? "任务执行", isPresented: Binding(get: { handoff.errorMessage != nil },
                                                  set: { if !$0 { handoff.errorMessage = nil } })) {
                Button("好") { handoff.errorMessage = nil }
            } message: { Text(handoff.errorMessage ?? "") }
    }
}

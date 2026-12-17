import AppKit
import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

/// Bindings are local to this Mac. A time filter (e.g. 今天) is never a routing key.
struct CodexTaskRequest: Identifiable {
    let id = UUID()
    let record: Capture
    let topic: String?
    let categoryName: String
    let prior: CodexDestination?
    let existing: CodexTaskReceipt?

    var attachmentNames: [String] {
        switch record.attachment {
        case .files(let urls): urls.map(\.lastPathComponent)
        case .image: ["图片"]
        case nil: []
        }
    }

    // Files are opt-in per send. Never put binary data into a deep link.
    func prompt(including indexes: Set<Int>) throws -> String {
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
            lines.append("所选本机附件\n" + paths.joined(separator: "\n"))
        }
        return lines.joined(separator: "\n\n")
    }
}

@MainActor
final class CodexTaskHandoff: ObservableObject {
    @Published var request: CodexTaskRequest?
    @Published var errorMessage: String?
    @Published private(set) var receipts: [UUID: CodexTaskReceipt]
    private var destinations: [String: CodexDestination]
    private let destinationsKey = "tasks.codex.destinations.v1"
    private let receiptsKey = "tasks.codex.receipts.v1"
    private let defaults: UserDefaults
    let client: CodexTaskClient
    private let openURL: (URL) -> Bool
    private var inFlight: Set<UUID> = []

    init(defaults: UserDefaults = .standard, client: CodexTaskClient = CodexTaskClient(),
         openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.defaults = defaults
        self.client = client
        self.openURL = openURL
        destinations = defaults.data(forKey: destinationsKey).flatMap {
            try? JSONDecoder().decode([String: CodexDestination].self, from: $0)
        } ?? [:]
        let saved = defaults.data(forKey: receiptsKey).flatMap {
            try? JSONDecoder().decode([UUID: CodexTaskReceipt].self, from: $0)
        } ?? [:]
        receipts = saved.mapValues { receipt in
            var result = receipt
            if result.phase == .sending { result.phase = .uncertain }
            return result
        }
    }

    private func topic(of record: Capture, in classifications: InboxClassificationStore) -> String? {
        classifications.selectedTopic(in: .task, selection: classifications.topicID(for: record))
    }

    func send(_ record: Capture, classifications: InboxClassificationStore, configure: Bool = false) {
        guard record.category == .task, !record.completed, record.archivedTaskStatus == nil,
              request == nil, !inFlight.contains(record.id) else { return }
        let topic = topic(of: record, in: classifications)
        let name = topic.map { classifications.title(in: .task, selection: $0) } ?? "未分类"
        let prior = topic.flatMap { destinations[$0] }
        let existing = receipts[record.id]
        let action = CodexTaskRequest(record: record, topic: topic, categoryName: name, prior: prior, existing: existing)
        if !configure, let existing, existing.phase != .failed && existing.phase != .interrupted {
            reveal(existing)
        } else if !configure, let prior, existing == nil, record.attachment == nil {
            submit(action, destination: prior, files: [], remember: true)
        } else {
            request = action
        }
    }

    func confirm(_ action: CodexTaskRequest, store: CaptureStore, classifications: InboxClassificationStore,
                 destination: CodexDestination, files: Set<Int>, remember: Bool) {
        guard request?.id == action.id else { return }
        request = nil
        guard let fresh = store.records.first(where: { $0.id == action.record.id }), fresh == action.record,
              topic(of: fresh, in: classifications) == action.topic else {
            errorMessage = "这条任务刚有变化，请核对后重新选择。"
            return
        }
        submit(action, destination: destination, files: files, remember: remember)
    }

    func forget(_ action: CodexTaskRequest) {
        guard let topic = action.topic else { return }
        destinations.removeValue(forKey: topic)
        defaults.set(try? JSONEncoder().encode(destinations), forKey: destinationsKey)
        request = nil
    }

    func reveal(_ receipt: CodexTaskReceipt) {
        guard let url = receipt.destination.threadURL, openURL(url) else {
            errorMessage = CodexTransferError.cannotOpen.localizedDescription
            return
        }
    }

    private func saveReceipts() {
        // Retain routing and IDs only. Never store another copy of the task or prompt.
        defaults.set(try? JSONEncoder().encode(receipts), forKey: receiptsKey)
    }

    private func submit(_ action: CodexTaskRequest, destination: CodexDestination, files: Set<Int>, remember: Bool) {
        let id = action.record.id
        guard inFlight.insert(id).inserted else { return }
        let receipt = CodexTaskReceipt(destination: destination)
        if destination.threadID != nil {
            receipts[id] = receipt
            saveReceipts()
        }
        Task {
            defer { inFlight.remove(id) }
            do {
                let prompt = try await Task.detached(priority: .userInitiated) {
                    try action.prompt(including: files)
                }.value
                if destination.threadID == nil {
                    guard openURL(try destination.draftURL(prompt)) else { throw CodexTransferError.cannotOpen }
                } else {
                    let queued = try await Task.detached(priority: .userInitiated) { [client] in
                        try client.submit(receipt, prompt: prompt)
                    }.value
                    receipts[id] = queued
                    saveReceipts()
                    // Without a running shared server, opening the exact thread
                    // gives the desktop client a chance to consume its local queue.
                    if queued.needsOpen { reveal(queued) }
                }
                if remember, let topic = action.topic {
                    destinations[topic] = destination
                    defaults.set(try? JSONEncoder().encode(destinations), forKey: destinationsKey)
                }
            } catch {
                if case CodexTransferError.uncertain = error {
                    var unknown = receipt
                    unknown.phase = .uncertain
                    receipts[id] = unknown
                } else if destination.threadID != nil {
                    receipts[id] = action.existing
                }
                saveReceipts()
                errorMessage = (error as? CodexTransferError)?.localizedDescription ?? "未能交给 Codex，请检查附件与本机应用。"
            }
        }
    }

    func refresh(only ids: Set<UUID>? = nil) async {
        let pending = receipts.filter { $0.value.phase.pending && (ids?.contains($0.key) ?? true) }
        guard !pending.isEmpty,
              let updates = try? await Task.detached(priority: .utility, operation: { [client] in
                  try client.check(pending)
              }).value, !Task.isCancelled else { return }
        var latest = receipts
        for (id, receipt) in updates where latest[id] == pending[id] { latest[id] = receipt }
        if receipts != latest { receipts = latest; saveReceipts() }
    }
}

struct CodexTaskStatusLine: View {
    @ObservedObject var handoff: CodexTaskHandoff
    let record: Capture

    private func label(_ phase: CodexTaskReceipt.Phase) -> (String, String) {
        switch phase {
        case .sending: ("正在发送", "arrow.up.circle")
        case .queued: ("已排队", "clock")
        case .working: ("处理中", "play.circle")
        case .review: ("待验收", "checkmark.circle")
        case .failed: ("处理失败", "exclamationmark.circle")
        case .interrupted: ("已中断", "pause.circle")
        case .uncertain: ("待核对", "questionmark.circle")
        }
    }

    var body: some View {
        if let receipt = handoff.receipts[record.id] {
            let value = label(receipt.phase)
            Button { handoff.reveal(receipt) } label: {
                Label("Codex · " + value.0, systemImage: value.1)
                    .font(.system(size: 11, weight: .medium)).lineLimit(1)
                    .foregroundStyle(receipt.phase == .review ? SuishouTheme.accent : SuishouTheme.workspaceSecondaryText)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(receipt.phase == .sending)
            .help("打开 Codex 对话「" + receipt.destination.title + "」")
            .accessibilityIdentifier("codexTaskStatus")
            .padding(.bottom, 6)
        }
    }
}

extension View {
    func codexTaskHandoff(_ handoff: CodexTaskHandoff, store: CaptureStore, classifications: InboxClassificationStore,
                          isOpenTask: @escaping (UUID) -> Bool) -> some View {
        modifier(CodexTaskPresentation(handoff: handoff, store: store, classifications: classifications, isOpenTask: isOpenTask))
    }
}

private struct CodexTaskPresentation: ViewModifier {
    @ObservedObject var handoff: CodexTaskHandoff
    let store: CaptureStore
    let classifications: InboxClassificationStore
    let isOpenTask: (UUID) -> Bool
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let pending: Set<UUID> = phase == .active ? Set(handoff.receipts.compactMap { id, receipt in
            receipt.phase.pending && isOpenTask(id) ? id : nil
        }) : []
        content
            .sheet(item: $handoff.request) { request in
                CodexDestinationSheet(request: request, client: handoff.client, forget: { handoff.forget(request) }) {
                    handoff.confirm(request, store: store, classifications: classifications,
                                    destination: $0, files: $1, remember: $2)
                }
            }
            .alert("交给 Codex", isPresented: Binding(get: { handoff.errorMessage != nil },
                                                  set: { if !$0 { handoff.errorMessage = nil } })) {
                Button("好") { handoff.errorMessage = nil }
            } message: { Text(handoff.errorMessage ?? "") }
            .task(id: pending) {
                guard !pending.isEmpty else { return }
                // Check immediately on return, then back off. A forgotten
                // queue entry should not launch processes indefinitely.
                var delay = 2
                let limit = ContinuousClock.now + .seconds(900)
                while !Task.isCancelled && ContinuousClock.now < limit {
                    await handoff.refresh(only: pending)
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    delay = min(60, delay * 2)
                }
            }
    }
}

import SwiftUI
import Combine

struct InlineContextFlow: NSViewRepresentable {
    let store: CaptureStore
    let clipboard: ClipboardStore
    let documents: JournalDocumentStore
    let open: (FlowLink) -> Void
    let back: () -> Void

    func makeCoordinator() -> FlowSession { FlowSession() }
    func makeNSView(context: Context) -> FlowBoard {
        let view = FlowBoard(frame: NSRect(origin: .zero, size: flowCanvas))
        view.onReturn = back
        view.onOpen = open
        view.playIntroIfNeeded()
        context.coordinator.connect(view, store: store, clipboard: clipboard, documents: documents)
        return view
    }
    func updateNSView(_ view: FlowBoard, context: Context) {
        view.onReturn = back
        view.onOpen = open
    }
    static func dismantleNSView(_ view: FlowBoard, coordinator: FlowSession) { coordinator.stop() }
}

@MainActor
final class FlowSession {
    private weak var board: FlowBoard?
    private var observations = Set<AnyCancellable>()
    private var pending: Task<Void, Never>?
    private var refresh: (() -> Void)?

    func connect(_ view: FlowBoard, store: CaptureStore, clipboard: ClipboardStore, documents: JournalDocumentStore) {
        board = view
        if let period = UserDefaults.standard.object(forKey: "flow.period") as? Int,
            flowPeriods.indices.contains(period)
        {
            view.f.period = period
        }
        refresh = { [weak self] in
            self?.schedule(records: store.records, deletions: store.collectionDeletions, clipboard: clipboard.entries, days: documents.days)
        }
        // Read the published values after the store has finished committing a batch.
        let notices = NotificationCenter.default
        Publishers.MergeMany([
            store.$records.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            documents.$days.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            clipboard.$entries.dropFirst().map { $0.compactMap(\.inboxCaptureID) }
                .removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            notices.publisher(for: .NSCalendarDayChanged).map { _ in () }.eraseToAnyPublisher(),
            notices.publisher(for: .NSSystemTimeZoneDidChange).map { _ in () }.eraseToAnyPublisher(),
            notices.publisher(for: NSApplication.didBecomeActiveNotification).map { _ in () }
                .eraseToAnyPublisher(),
        ])
        .debounce(for: .milliseconds(160), scheduler: RunLoop.main)
        .sink { [weak self] _ in self?.refresh?() }
        .store(in: &observations)
        refresh?()
    }

    private func schedule(records: [Capture], deletions: [CaptureDeletion], clipboard: [ClipboardEntry], days: [String: JournalDay]) {
        pending?.cancel()
        let ids = Set(clipboard.compactMap(\.inboxCaptureID))
        pending = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                FlowStatistics.make(records: records, clipboardIDs: ids, days: days, deletions: deletions)
            }
            let stats = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            self?.board?.display(stats)
        }
    }

    func stop() {
        observations.removeAll()
        pending?.cancel()
        refresh = nil
        board?.shutdown()
    }
}

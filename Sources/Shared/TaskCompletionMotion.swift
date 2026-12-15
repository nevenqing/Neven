import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Only grouping uses the pre-completion state. Details, sync and undo always
/// read from CaptureStore, even while the checkmark is still being drawn.
struct TaskCompletionPlacement: Equatable {
    fileprivate var pending: [UUID: TaskCompletionUndo] = [:]
    var isEmpty: Bool { pending.isEmpty }

    func holds(_ record: Capture) -> Bool {
        guard let notice = pending[record.id] else { return false }
        return record.kind == .task && record.archivedTaskStatus == nil && record.taskCompletedAt == notice.completedAt
    }

    func forGrouping(_ records: [Capture]) -> [Capture] {
        guard !isEmpty else { return records }
        var result = records
        var successors = Set<UUID>()
        for index in result.indices where result[index].completed && holds(result[index]) {
            if let successor = pending[result[index].id]?.successorID { successors.insert(successor) }
            result[index].completed = false
        }
        if !successors.isEmpty {
            result.removeAll { successors.contains($0.id) && $0.updatedAt == $0.createdAt }
        }
        return result
    }

    func displayed(_ grouped: Capture) -> Capture {
        guard holds(grouped) else { return grouped }
        var record = grouped
        record.completed = true
        return record
    }
}

@MainActor
final class TaskCompletionMotion: ObservableObject {
    @Published private(set) var placement = TaskCompletionPlacement()

    func toggle(_ id: UUID, store: CaptureStore, reduceMotion: Bool) {
        guard let task = store.records.first(where: { $0.id == id }), task.kind == .task,
              task.archivedTaskStatus == nil else { return }
        if task.completed {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                store.toggleCompleted(id, offerUndo: true)
                guard store.records.first(where: { $0.id == id })?.completed == false else { return }
                placement.pending[id] = nil
                acknowledge()
            }
            return
        }
        let now = Date()
        store.toggleCompleted(id, now: now, offerUndo: true)
        guard let notice = store.undoCompletion, notice.taskID == id, notice.completedAt == now else { return }
        acknowledge()
        guard !reduceMotion else { return }
        placement.pending[id] = notice
        // Independent holds let another row be checked immediately. An old
        // timer must never release a second completion of the same record.
        Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
            guard let self, placement.pending[id] == notice else { return }
            withAnimation(.snappy(duration: 0.22)) { self.placement.pending[id] = nil }
        }
    }

    func undo(_ notice: TaskCompletionUndo, store: CaptureStore, reduceMotion: Bool) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
            guard store.undoTaskCompletion(notice) else { return }
            placement.pending[notice.taskID] = nil
            acknowledge()
        }
    }

    private func acknowledge() {
#if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
#endif
    }
}

struct TaskCheckStroke: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.width * 0.23, y: rect.height * 0.52))
        path.addLine(to: CGPoint(x: rect.width * 0.44, y: rect.height * 0.72))
        path.addLine(to: CGPoint(x: rect.width * 0.78, y: rect.height * 0.29))
        return path
    }
}

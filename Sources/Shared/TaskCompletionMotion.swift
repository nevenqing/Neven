import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Physical swipe directions are independent of the UI writing direction.
/// Distance commits a slow pull. A deliberate flick needs both travel and
/// velocity. Pulling back toward the center always gets a chance to cancel.
enum TaskReviewSwipe {
    enum Outcome { case skip, complete, cancel }
    static func progress(_ dx: CGFloat, width: CGFloat) -> CGFloat {
        min(1, abs(dx) / (max(1, width) * 0.27))
    }

    static func release(_ dx: CGFloat, speed: CGFloat, width: CGFloat) -> Outcome {
        guard width > 0, dx != 0 else { return .cancel }
        if speed * dx < 0 && abs(speed) > 350 { return .cancel }
        let flick = abs(dx) >= width * 0.16 && abs(speed) > 700 && speed * dx > 0
        guard progress(dx, width: width) >= 1 || flick else { return .cancel }
        return dx > 0 ? .complete : .skip
    }
}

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
        placement.pending[id] = notice
        // Independent holds let another row be checked immediately. An old
        // timer must never release a second completion of the same record.
        Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            guard let self, placement.pending[id] == notice else { return }
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { self.placement.pending[id] = nil }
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

/// Kept inside the app so that the task title never appears on the lock screen.
struct TaskCompletionToast: View {
    let title: String
    let undo: () -> Void

    #if os(macOS)
    private let size = 16
    private let font = Font.system(size: 13)
    private let target: CGFloat = 30
    private let actionID = "undoTaskCompletion"
    #else
    private let size = 19
    private let font = Font.subheadline
    private let target: CGFloat = 44
    private let actionID = "phoneUndoTaskCompletion"
    #endif

    var body: some View {
        HStack(spacing: 7) {
            NevenActionIcon.done.image(size)
                .foregroundStyle(.tint).accessibilityHidden(true)
            Text(title.isEmpty ? "任务已完成" : "已完成「\(title)」")
                .lineLimit(1).truncationMode(.middle)
                .accessibilityIdentifier("completedTaskTitle")
            Button(action: undo) {
                Text("撤销").fontWeight(.semibold).foregroundStyle(.tint)
                    .fixedSize()
                    .frame(minWidth: target + 6, minHeight: target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("撤销完成")
            .accessibilityHint(Text(verbatim: title))
            .accessibilityIdentifier(actionID)
            #if os(macOS)
            .help("撤销完成（⌘Z）")
            #endif
        }
        .font(font)
        .padding(.leading, 13).padding(.trailing, 7).padding(.vertical, 2)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.primary.opacity(0.09), lineWidth: 0.5).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.10), radius: 7, y: 2)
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

import Foundation

@main @MainActor
struct TaskCompletionFlow {
    static func main() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = temp.appendingPathComponent("captures.json")
        let store = CaptureStore(fileURL: file)
        for width: CGFloat in [272, 355, 520] {
            for sign: CGFloat in [-1, 1] {
                let end: TaskReviewSwipe.Outcome = sign > 0 ? .complete : .skip
                let dx = width * sign
                precondition(TaskReviewSwipe.release(dx * 0.27, speed: 0, width: width) == end)
                precondition(TaskReviewSwipe.release(dx * 0.26, speed: 0, width: width) == .cancel)
                precondition(TaskReviewSwipe.release(dx * 0.10, speed: 1400 * sign, width: width) == .cancel)
                precondition(TaskReviewSwipe.release(dx * 0.18, speed: 870 * sign, width: width) == end)
                precondition(TaskReviewSwipe.release(dx * 0.34, speed: -510 * sign, width: width) == .cancel)
                precondition(TaskReviewSwipe.release(0, speed: -1600 * sign, width: width) == .cancel)
            }
        }
        print("PASS card threshold, flick, short drag and reversing on three widths")
        let deck = CaptureStore(fileURL: temp.appendingPathComponent("deck.json"))
        let a = deck.add("处理报告", kindOverride: .task)!
        let b = deck.add("明天 9:00 浇水", kindOverride: .task, taskRecurrence: .init(frequency: .daily))!
        let one = deck.completeForReview(a.id, revision: a.updatedAt)!
        precondition(deck.completeForReview(a.id, revision: a.updatedAt) == nil)
        let two = deck.completeForReview(b.id, revision: b.updatedAt)!
        precondition(deck.undoCompletion == nil && deck.records.count == 3)
        precondition(deck.undoReviewedCompletion(two) && deck.undoReviewedCompletion(one))
        precondition(deck.records.count == 2 && deck.records.allSatisfy { !$0.completed })
        precondition(!deck.undoReviewedCompletion(two) && deck.completeForReview(b.id, revision: b.updatedAt) == nil)
        let current = deck.records.first { $0.id == b.id }!
        let three = deck.completeForReview(b.id, revision: current.updatedAt)!
        let child = deck.records.first { $0.id == three.notice.successorID }!
        precondition(deck.applySchedule(.init(date: child.dueDate, precision: .time, reminderMinutes: 15),
                                        for: child.id, replacing: TaskSchedule(child)))
        precondition(!deck.undoReviewedCompletion(three) && deck.records.count == 3)
        print("PASS review stack, stale gestures and protected recurrence edits")
        let motion = TaskCompletionMotion()
        let check = CaptureStore(fileURL: temp.appendingPathComponent("reminders.json"))
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .now)!
        let timed = check.add("提醒我明天下午三点开会，提前十分钟提醒我", kindOverride: .task)!
        let day = check.add("明天整理产品方案", kindOverride: .task)!
        let expected = timed.workspaceDeadline!.date.addingTimeInterval(-600)
        precondition(timed.effectiveReminder == 10 && timed.deadlinePrecision == .time)
        precondition(Calendar.current.isDate(timed.dueDate!, inSameDayAs: tomorrow))
        precondition(TaskAlertPlan.intent("提前半小时提醒我") == 30 && TaskAlertPlan.intent("不用提醒我") == -1)
        precondition(TaskAlertPlan.intent("提前 15 分钟提醒我") == 15)
        precondition(TaskAlertPlan.make(day, timedByDefault: true, now: .now) == nil)
        let plan = TaskAlertPlan.upcoming(check.records, timedByDefault: false, now: .now, phone: [:])
        precondition(plan.count == 1 && plan.first?.fire == expected)
        precondition(TaskAlertPlan.upcoming(check.records, timedByDefault: true, now: .now, phone: [timed.id: expected]).isEmpty)
        let next = TaskSchedule(date: expected, precision: .time, recurrence: .init(frequency: .weekly), reminderMinutes: 5)
        precondition(check.applySchedule(next, for: timed.id, replacing: TaskSchedule(timed)))
        let moved = TaskAlertPlan.upcoming(check.records, timedByDefault: true, now: .now, phone: [timed.id: expected])
        precondition(moved.count == 1 && moved.first?.fire == expected.addingTimeInterval(-300))
        let checkMotion = TaskCompletionMotion()
        checkMotion.toggle(timed.id, store: check, reduceMotion: true)
        let recurringPlans = TaskAlertPlan.upcoming(check.records, timedByDefault: false, now: .now, phone: [:])
        precondition(recurringPlans.count == 1 && recurringPlans[0].id != timed.id && recurringPlans[0].fire > expected)
        let successor = check.records.first { $0.id == recurringPlans[0].id }!
        let previousCompletion = check.undoCompletion!
        precondition(successor.reminderMinutes == 5)
        precondition(check.applySchedule(.init(date: successor.dueDate, precision: .time, reminderMinutes: -1),
                                         for: successor.id, replacing: TaskSchedule(successor)))
        precondition(check.undoCompletion == nil && !check.undoTaskCompletion(previousCompletion))
        precondition(check.records.contains { $0.id == successor.id && $0.reminderMinutes == -1 })
        precondition(TaskAlertPlan.upcoming(check.records, timedByDefault: true, now: .now, phone: [:]).isEmpty)
        let ordinary = check.add("明天下午四点开会", kindOverride: .task)!
        precondition(TaskAlertPlan.make(ordinary, timedByDefault: false, now: .now) == nil)
        precondition(TaskAlertPlan.make(ordinary, timedByDefault: true, now: .now) != nil)
        check.delete(ordinary.id)
        precondition(TaskAlertPlan.upcoming(check.records, timedByDefault: true, now: .now, phone: [:]).isEmpty)
        print("PASS reminder defaults, voice intent, lead time, iPhone receipt, move, repeat, silence, delete")
        let first = store.add("确认计划", kindOverride: .task)!
        let recurring = store.add("明天 15:30 整理记录", kindOverride: .task,
                                  taskRecurrence: .init(frequency: .daily))!
        var writes = 0
        store.onLocalSyncChange = { writes += 1 }

        // No suspension here. Both toggles must be durable before the first frame.
        motion.toggle(first.id, store: store, reduceMotion: false)
        let oldNotice = store.undoCompletion!
        motion.toggle(recurring.id, store: store, reduceMotion: false)
        let repeatNotice = store.undoCompletion!
        let nextID = repeatNotice.successorID!
        let persisted = CaptureStore(fileURL: file).records
        precondition(writes == 2 && persisted.filter(\.completed).count == 2)
        precondition(persisted.count == 3 && persisted.contains { $0.id == nextID && !$0.completed })
        let grouped = motion.placement.forGrouping(store.records)
        precondition(grouped.count == 2 && grouped.allSatisfy { !$0.completed && motion.placement.displayed($0).completed })
        print("PASS consecutive checks persist immediately and hold only the visible rows")

        motion.undo(oldNotice, store: store, reduceMotion: false)
        precondition(writes == 2 && store.undoCompletion == repeatNotice)
        motion.undo(repeatNotice, store: store, reduceMotion: false)
        precondition(writes == 3 && store.records.count == 2)
        precondition(store.undoCompletion == oldNotice && !store.undoTaskCompletion(repeatNotice))
        precondition(store.records.contains { $0.id == recurring.id && !$0.completed && $0.taskRecurrence == recurring.taskRecurrence })
        precondition(store.records.contains { $0.id == first.id && $0.completed && motion.placement.holds($0) })
        print("PASS immediate undo removes only the matching recurrence and rejects stale undo")

        motion.toggle(first.id, store: store, reduceMotion: false)
        precondition(motion.placement.isEmpty && store.records.allSatisfy { !$0.completed } && store.undoCompletion == nil)
        motion.toggle(first.id, store: store, reduceMotion: false)
        motion.toggle(recurring.id, store: store, reduceMotion: true)
        let reduced = motion.placement.forGrouping(store.records)
        precondition(reduced.count == 2 && reduced.allSatisfy { !$0.completed && motion.placement.displayed($0).completed })
        try await Task.sleep(for: .milliseconds(400))
        precondition(motion.placement.forGrouping(store.records).count == 2)
        motion.undo(store.undoCompletion!, store: store, reduceMotion: true)
        precondition(store.records.count == 2 && writes == 7)
        for _ in 0..<100 where !motion.placement.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(motion.placement.isEmpty && writes == 7)
        precondition(motion.placement.forGrouping(store.records) == store.records)
        precondition(store.records.contains { $0.id == first.id && $0.completed })
        print("PASS rapid recheck, reduced motion and visual cleanup without additional sync writes")
        try verifyBurst(in: temp)

        // A menu opened while a notice is visible can be used after it fades.
        let edited = CaptureStore(fileURL: temp.appendingPathComponent("edited.json"))
        let changed = edited.add("稍后修改", kindOverride: .task)!
        edited.toggleCompleted(changed.id, offerUndo: true)
        let stale = edited.undoCompletion!
        store.toggleCompleted(recurring.id, offerUndo: true)
        let menu = store.undoCompletion!
        let rolling = CaptureStore(fileURL: temp.appendingPathComponent("rolling.json"))
        let early = rolling.add("先完成", kindOverride: .task)!
        let late = rolling.add("后完成", kindOverride: .task)!
        rolling.toggleCompleted(early.id, offerUndo: true)
        rolling.toggleCompleted(late.id, offerUndo: true)
        try await Task.sleep(for: .seconds(2))
        precondition(rolling.undoLastChange() && rolling.undoCompletion?.taskID == early.id)
        for _ in 0..<120 where store.undoCompletion != nil || edited.undoCompletion != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(store.undoCompletion == nil && edited.undoCompletion == nil && !store.undoLastChange())
        precondition(rolling.undoCompletion?.taskID == early.id && rolling.undoLastChange())
        precondition(rolling.undoCompletion == nil && rolling.records.allSatisfy { !$0.completed })
        precondition(!store.undoTaskCompletion(oldNotice))
        precondition(store.undoTaskCompletion(menu) && !store.undoTaskCompletion(menu))
        precondition(store.undoCompletion == nil && !store.undoLastChange())
        precondition(store.records.count == 2 && store.records.contains { $0.id == recurring.id && !$0.completed })
        precondition(edited.setTaskMarkdown("另一端的修改", for: changed.id))
        precondition(!edited.undoTaskCompletion(stale) && edited.records[0].completed)
        precondition(edited.records[0].taskMarkdown == "另一端的修改")

        precondition(store.delete(first.id))
        let deleted = store.undoDeletion!
        store.dismissUndoNotice(deleted)
        precondition(store.undoDeletionFromMenu(deleted))
        precondition(store.delete(first.id))
        precondition(!store.undoDeletionFromMenu(deleted))
        precondition(store.undoDeletionFromMenu(store.undoDeletion!))
        print("PASS open menu survives feedback timeout, rejects changed tasks, repeated undo and replacement deletions")
    }

    static func verifyBurst(in temp: URL) throws {
        let store = CaptureStore(fileURL: temp.appendingPathComponent("burst.json"))
        let ids = ["第一条", "第二条", "第三条"].map { store.add($0, kindOverride: .task)!.id }
        for id in ids { store.toggleCompleted(id, offerUndo: true) }
        for id in ids.reversed() {
            precondition(store.undoCompletion?.taskID == id && store.undoLastChange())
        }
        precondition(store.undoCompletion == nil && store.records.allSatisfy { !$0.completed })

        // Reopening a middle task must not put it back into the undo queue.
        for id in ids { store.toggleCompleted(id, offerUndo: true) }
        store.toggleCompleted(ids[1], offerUndo: true)
        precondition(store.undoCompletion?.taskID == ids[2] && store.undoLastChange())
        precondition(store.undoCompletion?.taskID == ids[0] && store.undoLastChange())

        // A sync changes the top and a buried action. Only the untouched one remains.
        for id in ids { store.toggleCompleted(id, offerUndo: true) }
        let stale = store.undoCompletion!
        var incoming = store.folderSyncDocument!
        for index in incoming.records.indices where incoming.records[index].id != ids[0] {
            incoming.records[index].taskMarkdown = "另一端补充"
            incoming.records[index].updatedAt = incoming.records[index].updatedAt.addingTimeInterval(1)
        }
        let merged = try store.applyFolderSync(incoming)
        precondition(merged && !store.undoTaskCompletion(stale))
        precondition(store.undoCompletion?.taskID == ids[0] && store.undoLastChange())
        precondition(store.records.filter { $0.completed && $0.taskMarkdown == "另一端补充" }.count == 2)
        precondition(store.undoCompletion == nil && !store.undoLastChange())
        print("PASS consecutive completion undo skips manually reopened and remotely changed tasks")
    }
}

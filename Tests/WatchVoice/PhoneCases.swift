import Foundation

@main @MainActor struct VoicePhoneTests {
    static func verifyEngines() async throws {
        let normal = try await PhoneWatchVoiceInbox.recognize(primaryLimit: 1, fallbackLimit: 1,
            primary: { " 主识别 " }, fallback: { preconditionFailure("unexpected fallback") })
        precondition(normal == "主识别")
        let alternate = try await PhoneWatchVoiceInbox.recognize(primaryLimit: 1, fallbackLimit: 1,
            primary: { " \n " }, fallback: { "备用听写" })
        precondition(alternate == "备用听写")
        let late = try await PhoneWatchVoiceInbox.recognize(primaryLimit: 0.02, fallbackLimit: 1,
            primary: {
                try? await Task.sleep(for: .seconds(5))
                return "迟到的旧结果"
            }, fallback: { "新结果" })
        precondition(late == "新结果")
        let cancelled = Task {
            try await PhoneWatchVoiceInbox.recognize(primaryLimit: 1, fallbackLimit: 1,
                primary: { try await Task.sleep(for: .seconds(5)); return "错误" },
                fallback: { preconditionFailure("cancelled request should not start dictation") })
        }
        try await Task.sleep(for: .milliseconds(10))
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure() } catch is CancellationError {}
        print("PASS primary success, blank and timeout fallback, late response and cancellation isolation")
    }

    static func complete(_ inbox: PhoneWatchVoiceInbox) async throws {
        try await Task.sleep(for: .milliseconds(10))
        for _ in 0..<250 where inbox.isProcessing { try await Task.sleep(for: .milliseconds(8)) }
        precondition(!inbox.isProcessing && UIApplication.shared.assertions == 0)
    }
    static func main() async throws {
        try await verifyEngines()
        let file = Fixture.base.appendingPathComponent("captures.json")
        let store = CaptureStore(fileURL: file)
        let spool = WatchVoiceSpool.local
        let wc = WCSession.default
        let sync = FixtureSync()
        let old = UUID()
        store.add("已有速记", id: old, kindOverride: .thought, quickMemoText: "已有速记")
        defer {
            Fixture.prefs.removePersistentDomain(forName: "test.suishou.voice." + Fixture.base.lastPathComponent)
            try? FileManager.default.removeItem(at: Fixture.base)
        }
        let entries = (0...7).map { WatchVoiceRecording(startedAt: Date(timeIntervalSince1970: Double($0))) }
        func insert(_ entry: WatchVoiceRecording) throws {
            try Data([1, 2]).write(to: spool.makeRecording(entry))
        }
        for entry in entries.prefix(7) {
            try insert(entry)
            Fixture.failing.insert(entry.id)
        }
        let inbox = PhoneWatchVoiceInbox(store: store, sync: sync)
        inbox.resumePending()
        try await complete(inbox)
        precondition(wc.updates.last?.saved == [old])
        precondition(wc.updates.last?.needsAttention.count == 7 && wc.updates.last?.pending.count == 7)
        precondition(inbox.pendingItems.count == 7 && inbox.issueLabel(for: entries[2].id) == "未识别到文字")
        precondition(inbox.pendingItems.first?.id == entries[6].id)
        precondition(Fixture.fallbacks.count == 7 && inbox.lastOutcome?.saved == false && sync.requests == 0)
        print("PASS legacy saved receipt recovered, 7 unknown clips retained by ID")
        let fresh = entries[7]
        try insert(fresh)
        wc.isReachable = true
        inbox.resumePending()
        inbox.resumePending()
        try await complete(inbox)
        precondition(
            Fixture.attempts.count == 8 && store.records.count == 2 && wc.updates.last!.saved.contains(fresh.id))
        precondition(wc.updates.contains { $0.transcribing == fresh.id })
        precondition(!spool.pending().contains { $0.id == fresh.id })
        precondition(inbox.lastOutcome?.saved == true && sync.requests == 1)
        precondition(
            wc.outstandingUserInfoTransfers.contains { WatchVoiceRecording.savedID($0.userInfo) == fresh.id })
        print("PASS new take transcribed once, last state delivered, failed history unaffected")
        let second = PhoneWatchVoiceInbox(store: store, sync: sync)
        second.resumePending()
        try await complete(second)
        precondition(wc.updates.last!.saved.contains(fresh.id) && Fixture.attempts.count == 8)
        Fixture.failing.remove(entries[3].id)
        second.retry(entries[3].id)
        try await complete(second)
        precondition(Fixture.attempts.count == 9 && second.pendingCount == 6 && store.records.count == 3)
        precondition(second.pendingItems.allSatisfy { second.issueLabel(for: $0.id) == "未识别到文字" })
        let recovered = UUID()
        let missing = UUID()
        store.add("旧编号回执", id: recovered, kindOverride: .thought, quickMemoText: "旧编号回执")
        second.session(wc, didReceiveApplicationContext: WatchVoiceQuery(ids: [recovered, missing]).metadata)
        try await complete(second)
        precondition(wc.updates.last!.saved.contains(recovered) && !wc.updates.last!.saved.contains(missing))
        print("PASS restart, targeted retry, recovery query and missing-ID protection")
        try insert(fresh)
        second.resumePending()
        try await complete(second)
        precondition(Fixture.attempts.count == 9 && store.records.count == 4 && spool.pending().count == 6)
        Fixture.failing.removeAll()
        second.retryPending()
        try await complete(second)
        precondition(second.pendingCount == 0 && store.records.count == 10 && Fixture.attempts.count == 15)
        print("PASS duplicate delivery, batch retry, no pending audio after text saved")

        let stale = WatchVoiceRecording(startedAt: .distantPast)
        try insert(stale)
        Fixture.failing.insert(stale.id)
        struct Prior: Encodable {
            let reason = "empty"
            let after = Date.distantPast
            let emptyAttempts: Int?
        }
        let key = "watchVoice.retries.v1"
        Fixture.prefs.set(try JSONEncoder().encode([stale.id: Prior(emptyAttempts: 1)]), forKey: key)
        let third = PhoneWatchVoiceInbox(store: store, sync: sync)
        third.resumePending()
        try await complete(third)
        precondition(third.pendingCount == 1 && third.lastOutcome == nil && Fixture.attempts.count == 16)
        let restarted = PhoneWatchVoiceInbox(store: store, sync: sync)
        restarted.resumePending()
        try await complete(restarted)
        precondition(restarted.pendingCount == 1 && restarted.lastOutcome == nil && Fixture.attempts.count == 16)
        Fixture.failing.remove(stale.id)
        restarted.retry(stale.id)
        try await complete(restarted)
        precondition(restarted.pendingCount == 0 && restarted.lastOutcome?.saved == true && store.hasProcessed(stale.id))
        precondition(Fixture.attempts.count == 17 && spool.pending().isEmpty)
        print("PASS repeated empty clips retained without spurious alerts, recovery by explicit retry")

        let calendar = Calendar(identifier: .gregorian)
        let recorded = calendar.date(from: DateComponents(year: 2024, month: 12, day: 31, hour: 23, minute: 55))!
        let expected = calendar.date(from: DateComponents(year: 2025, month: 1, day: 1, hour: 15))!
        func capture(_ text: String) async throws -> Capture {
            let entry = WatchVoiceRecording(startedAt: recorded)
            Fixture.transcripts[entry.id] = text
            try insert(entry)
            restarted.resumePending()
            try await complete(restarted)
            let fresh = CaptureStore(fileURL: file)
            let capture = fresh.records.first { $0.id == entry.id }!
            let task = capture.kind == .task
            precondition(capture.createdAt == recorded && capture.origin == .watchVoice && capture.topicAssignment == nil)
            precondition(spool.pending().isEmpty && restarted.lastOutcome?.isTask == task)
            let receipt = wc.messages.first { WatchVoiceRecording.savedID($0) == entry.id }!
            precondition((receipt["isTask"] as? Bool) == task && receipt.count == 3)
            precondition((wc.updates.last?.savedTasks?.contains(entry.id) == true) == task)
            return capture
        }
        let command = "明天下午三点提醒我给物业打电话。"
        let task = try await capture(command)
        precondition(task.kind == .task && task.quickMemoText == nil && task.dueDate == expected)
        precondition(task.taskDisplayTitle == "给物业打电话" && task.originalTaskInput == command)
        let item = try await capture("记个任务，明天去银行。")
        precondition(item.taskDisplayTitle == "去银行" && item.dueDate == calendar.startOfDay(for: expected))
        let undated = try await capture("提醒我买牛奶。")
        precondition(undated.kind == .task && undated.dueDate == nil && undated.taskDisplayTitle == "买牛奶")
        precondition(undated.originalTaskInput == "提醒我买牛奶。")
        let future = try await capture("明早九点去买咖啡。")
        precondition(future.kind == .task && calendar.component(.hour, from: future.dueDate!) == 9)
        let alarm = try await capture("半小时后提醒我关火。")
        precondition(alarm.taskDisplayTitle == "关火" && alarm.dueDate == recorded.addingTimeInterval(1800))
        let morning = try await capture("明天早上给薄荷浇水。")
        precondition(morning.kind == .task && morning.deadlinePrecision == .period("早上"))
        for text in ["我答应周五给他发一份报价。", "下周三之前提交报告。", "任务：明天去银行。",
                     "我需要预约看牙。", "明天和同事开会。", "提醒我买水果。"] {
            precondition(CaptureClassifier.watchTaskTitle(in: text, capturedAt: recorded) != nil, text)
        }
        let mixed = "今天和客户聊了新产品，对方非常感兴趣，我答应周五给他发一份报价。"
        let note = try await capture(mixed)
        precondition(note.kind == .thought && note.quickMemoText == mixed && note.dueDate == nil)
        for text in ["我觉得明天应该再想想。", "下周是不是可以考虑去一趟上海，看看有没有合作机会。",
                     "明天去银行吗？", "记个想法，明天早上给大家打电话。", "今天给客户发了报价。",
                     "今天阳光很好。", "昨天去银行。", "明天下午三点。", "明天开会，后天去图书馆。",
                     "https://example.org/", "收藏这篇文章", "任务完成得不错。", "今天开会很顺利。",
                     "明天去不去银行", "明天买些水果，顺便逛街。"] {
            precondition(CaptureClassifier.watchTaskTitle(in: text, capturedAt: recorded) == nil, text)
        }
        print("PASS watch notes and tasks, original text, offline dates, questions, history and mixed content")

        let target = CaptureStore(fileURL: Fixture.base.appendingPathComponent("target.json"))
        let snapshot = try JSONEncoder().encode(store.folderSyncDocument!)
        let received = try JSONDecoder().decode(CaptureDocument.self, from: snapshot)
        for _ in 0..<2 {
            let success = try target.applyFolderSync(received)
            precondition(success)
        }
        precondition(target.records.filter { $0.id == task.id } == [task])
        precondition(target.records.filter { $0.id == note.id } == [note])
        print("PASS repeated sync snapshot keeps task date, transcript, note, source and IDs")

        // Force the actual atomic store write to fail after initialization.
        let blocked = Fixture.base.appendingPathComponent("blocked.json")
        let unwritable = CaptureStore(fileURL: blocked)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        let failed = PhoneWatchVoiceInbox(store: unwritable, sync: sync)
        let unsafe = WatchVoiceRecording(startedAt: recorded)
        Fixture.transcripts[unsafe.id] = command
        let prior = sync.requests
        try insert(unsafe)
        failed.resumePending()
        try await complete(failed)
        precondition(!unwritable.hasProcessed(unsafe.id) && failed.issueLabel(for: unsafe.id) == "保存失败")
        precondition(spool.pending().map(\.id) == [unsafe.id] && sync.requests == prior)
        precondition(!wc.messages.contains { WatchVoiceRecording.savedID($0) == unsafe.id })
        precondition(!wc.outstandingUserInfoTransfers.contains { WatchVoiceRecording.savedID($0.userInfo) == unsafe.id })
        precondition(!wc.updates.contains { $0.saved.contains(unsafe.id) })
        print("PASS failed task write retains recording without sending a receipt")
    }
}

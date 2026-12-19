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
        let store = CaptureStore()
        let spool = WatchVoiceSpool.local
        let wc = WCSession.default
        let sync = CaptureFolderSync()
        let old = UUID()
        store.records = [.init(id: old, quickMemoText: "已有速记")]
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
        store.records.append(.init(id: recovered, quickMemoText: "旧编号回执"))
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
    }
}

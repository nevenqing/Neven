import Foundation

@main @MainActor
struct Cases {
    static let session = WCSession.default
    static let spool = WatchVoiceSpool.local
    static let recorder = WatchVoiceRecorder()
    static var ids: Set<UUID> { Set(spool.pending().map(\.id)) }
    static func start() async throws -> WatchVoiceRecording {
        let prior = ids
        recorder.begin()
        for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
        let new = spool.pending().filter { !prior.contains($0.id) }
        precondition(recorder.startedAt != nil && Fixture.lastAudio?.isRecording == true)
        precondition(new.count == 1 && Fixture.sessionActive)
        return new[0]
    }
    static func ack(_ record: WatchVoiceRecording) async throws {
        recorder.session(session, didReceiveUserInfo: record.receipt(isTask: false))
        try await Task.sleep(for: .milliseconds(15))
    }
    static func noQueueWork(_ operation: () async throws -> Void) async throws {
        let scans = Fixture.queueScans
        let sends = session.sends
        try await operation()
        precondition(Fixture.queueScans == scans, "unrelated feedback walked the queue")
        precondition(session.sends == sends, "unrelated feedback triggered new traffic")
    }

    static func verifyFaceTimer() throws {
        let start = Date(timeIntervalSinceReferenceDate: 500)
        let snapshot = WatchFaceStatus(day: .active, date: start, dayElapsed: 0)
        precondition(snapshot.dayTimer == start...start.addingTimeInterval(1800))
        let mark = start.addingTimeInterval(700)
        let marked = snapshot.updatingQuick(from: .init(day: .active, quick: true, date: mark,
                                                        dayElapsed: 700, quickAnchor: mark))
        precondition(marked.quickTimer == mark...snapshot.expiresAt && marked.dayTimer == snapshot.dayTimer)
        precondition(marked.updatingQuick(from: snapshot).quickTimer == nil)
        precondition(marked.valid(at: marked.expiresAt).quickTimer == nil)
        precondition(WatchFaceStatus(quick: true, date: start, quickAnchor: start.addingTimeInterval(1900)).quickTimer == nil)
        var paused = snapshot
        paused.day = .paused
        precondition(paused.dayTimer == nil)
        // One minute recorded, ten minutes paused, then a marked clip during recording.
        let now = start.addingTimeInterval(660)
        let resumed = WatchFaceStatus(day: .active, quick: true, date: now, dayElapsed: 60)
        let restored = try JSONDecoder().decode(WatchFaceStatus.self, from: JSONEncoder().encode(resumed))
        precondition(restored.dayTimer?.lowerBound == start.addingTimeInterval(600))
        let expired = restored.valid(at: restored.expiresAt)
        precondition(expired.dayTimer == nil && !expired.quick && expired.day == .idle)
        let legacy = try JSONDecoder().decode(WatchFaceStatus.self, from:
            Data(#"{"day":"active","quick":false,"date":500}"#.utf8))
        precondition(legacy.day == .active && legacy.dayTimer == nil && legacy.quickTimer == nil)
    }

    static func verifyProtocol() throws {
        let sample = (0..<300).map { _ in UUID() }
        let query = WatchVoiceQuery(ids: sample)
        let parsed = WatchVoiceQuery(metadata: query.metadata)!
        precondition(parsed.ids == Array(sample.prefix(128)))
        precondition(WatchVoiceQuery(metadata: ["suishou.voice.query.v1": sample.map(\.uuidString)]) == nil)
        let progress = WatchVoiceFeedback(
            saved: sample, pending: sample, needsAttention: sample, transcribing: sample[0])
        let decoded = WatchVoiceFeedback(metadata: progress.metadata)!
        precondition(decoded.saved == Array(sample.prefix(256)))
        precondition(decoded.discarded == nil)
        let removed = WatchVoiceFeedback(saved: [], pending: [], needsAttention: [], transcribing: nil, discarded: sample)
        precondition(WatchVoiceFeedback(metadata: removed.metadata)?.discarded == Array(sample.prefix(256)))
        precondition(decoded.pending == parsed.ids && decoded.needsAttention == parsed.ids)
        precondition(decoded.transcribing == sample[0])
        precondition(WatchVoiceFeedback(metadata: ["suishou.voice.feedback.v1": Data([0x7f])]) == nil)
        let original = WatchVoiceRecording()
        precondition(WatchVoiceRecording.savedID(original.receipt(isTask: true)) == original.id)
        precondition(WatchVoiceRecording.discardedID(original.discardReceipt) == original.id)
        precondition(WatchVoiceRecording.savedID(original.discardReceipt) == nil)
        precondition(WatchVoiceRecording.discardedID(original.receipt(isTask: false)) == nil)
        precondition(WatchVoiceRecording.discardedID(["kind": "suishou.voice.discarded.v1", "id": "bad"]) == nil)
        precondition(WatchVoiceRecording.savedID(progress.metadata) == nil)
        print("bounded queries and progress / corrupt payload / v1 receipt compatibility OK")
    }

    static func verifyLaunch() async throws {
        let stale = WatchVoiceRecording(startedAt: Date(timeIntervalSinceNow: -7200))
        try Data(repeating: 1, count: 512).write(to: spool.makeRecording(stale))
        recorder.deliverPending()
        precondition(recorder.status == .ready && ids == [stale.id])
        precondition(!recorder.isStarting && !Fixture.sessionActive && recorder.dayStartedAt == nil)
        try await ack(stale)
        precondition(recorder.status == .ready && ids.isEmpty)
        print("historical backlog and receipt invisible on new session OK")
    }

    static func verifyTaskReceipts() async throws {
        let first = try await start()
        recorder.stop()
        try await deliver(first.receipt(isTask: true), via: .message)
        precondition(ids.isEmpty && recorder.status == .savedTask)
        let next = try await start()
        recorder.stop()
        try await deliver(first.receipt(isTask: true))
        precondition(ids == [next.id] && recorder.status == .waiting)
        let feedback = WatchVoiceFeedback(saved: [next.id], savedTasks: [first.id, next.id],
                                          pending: [], needsAttention: [], transcribing: nil)
        precondition(WatchVoiceFeedback(metadata: feedback.metadata)?.savedTasks == [next.id])
        Fixture.refuseDelete = next.id
        try await deliver(feedback.metadata)
        precondition(ids == [next.id] && recorder.status == .cleanupPending)
        Fixture.refuseDelete = nil
        recorder.deliverPending()
        precondition(ids.isEmpty && recorder.status == .savedTask)
        let legacy = try await start()
        recorder.stop()
        try await deliver(["kind": "suishou.voice.saved.v1", "id": legacy.id.uuidString], via: .userInfo)
        precondition(ids.isEmpty && recorder.status == .saved)
        session.receivedApplicationContext = [:]
        print("task receipts by message and context, retry, old note-only phone OK")
    }

    static func verifyDiscardReceipts() async throws {
        let past = try await start()
        recorder.stop()
        let active = try await start()
        recorder.pause()
        try await deliver(active.discardReceipt, via: .message)
        try await deliver(past.discardReceipt, via: .userInfo)
        precondition(recorder.isPaused && ids == [active.id] && !session.transferred.contains(active.id))
        recorder.stop()
        let uploads = (session.outstandingFileTransfers + session.outstandingUserInfoTransfers).filter {
            WatchVoiceRecording(metadata: $0.userInfo)?.id == active.id
        }
        precondition(uploads.count == 2)
        let inFlight = WatchVoiceFeedback(saved: [], pending: [active.id], needsAttention: [], transcribing: active.id)
        try await deliver(inFlight.metadata)
        precondition(recorder.status == .transcribing)
        Fixture.inaccessible = active.id
        try await deliver(active.discardReceipt, via: .message)
        precondition(uploads.allSatisfy(\.cancelled) && ids == [active.id] && recorder.status == .cleanupPending)
        Fixture.inaccessible = nil
        Fixture.refuseDelete = active.id
        let messages = session.messages.count
        recorder.deliverPending()
        precondition(recorder.status == .cleanupPending && ids == [active.id])
        Fixture.refuseDelete = nil
        recorder.deliverPending()
        precondition(recorder.status == .discarded && ids.isEmpty && messages == session.messages.count)
        try await noQueueWork {
            try await deliver(active.discardReceipt, via: .userInfo)
            try await ack(active)
            let stale = WatchVoiceFeedback(saved: [], pending: [active.id], needsAttention: [active.id], transcribing: nil)
            try await deliver(stale.metadata)
        }
        precondition(recorder.status == .discarded && ids.isEmpty)
        let newest = try await start()
        recorder.stop()
        try await deliver(active.discardReceipt, via: .userInfo)
        precondition(recorder.status == .waiting && ids == [newest.id])
        let cleared = WatchVoiceFeedback(saved: [], pending: [], needsAttention: [], transcribing: nil,
                                         discarded: [newest.id, active.id])
        try await deliver(cleared.metadata)
        precondition(recorder.status == .discarded && ids.isEmpty)
        let historical = WatchVoiceRecording()
        try Data([1]).write(to: spool.makeRecording(historical))
        session.receivedApplicationContext = WatchVoiceFeedback(
            saved: [], pending: [], needsAttention: [], transcribing: nil, discarded: [historical.id]).metadata
        let relaunch = WatchVoiceRecorder()
        relaunch.deliverPending()
        precondition(ids.isEmpty && relaunch.status == .ready && !session.transferred.contains(historical.id))
        session.receivedApplicationContext = [:]
        let silent = try await start()
        recorder.stop()
        try await deliver(silent.emptyReceipt, via: .message)
        precondition(recorder.status == .noSpeech && ids.isEmpty)
        try await deliver(WatchVoiceFeedback(saved: [], pending: [silent.id], needsAttention: [],
                                             transcribing: silent.id).metadata)
        precondition(recorder.status == .noSpeech)
        let offline = try await start()
        recorder.stop()
        try await deliver(WatchVoiceFeedback(saved: [], pending: [], needsAttention: [], transcribing: nil,
                                             noSpeech: [offline.id]).metadata)
        precondition(ids == [offline.id], "A hint alone cannot authorize removal")
        try await deliver(WatchVoiceFeedback(saved: [], pending: [], needsAttention: [], transcribing: nil,
                                             discarded: [offline.id], noSpeech: [offline.id]).metadata)
        precondition(recorder.status == .noSpeech && ids.isEmpty)
        print("discard via message, user info and restart / empty take distinguished / no false save OK")
    }

    static func verifyPauseResume() async throws {
        let entry = try await start()
        let start = recorder.startedAt
        let source = Fixture.lastAudio!
        let file = spool.audio(for: entry.id)
        let prefix = try Data(contentsOf: file)
        Fixture.db = -23
        for value: Float in [.nan, .infinity, -.infinity, -100] {
            Fixture.db = value
            precondition(recorder.level() == 0)
        }
        Fixture.db = -23
        let level: Double = recorder.level()
        precondition(level.isFinite && level > 0 && level <= 1)
        recorder.pause()
        precondition(recorder.startedAt == start && recorder.isPaused && !source.isRecording)
        let before: TimeInterval = recorder.elapsed
        precondition(before == 1 && recorder.level() == 0)
        try await Task.sleep(for: .milliseconds(45))
        precondition(abs(before - recorder.elapsed) < 0.01)
        recorder.deliverPending()
        await recorder.handleConnectivityWake()
        try await ack(entry)
        precondition(ids == [entry.id] && !session.transferred.contains(entry.id))
        precondition(recorder.resume())
        precondition(!recorder.isPaused && recorder.startedAt == start && source.isRecording)
        precondition(ids == [entry.id] && Fixture.lastAudio === source)
        let combined = try Data(contentsOf: file)
        precondition(combined.starts(with: prefix) && combined.count > prefix.count)
        recorder.pause()
        recorder.stop()
        precondition(recorder.startedAt == nil && !recorder.isPaused && !Fixture.sessionActive)
        precondition(ids == [entry.id] && session.transferred.contains(entry.id))
        let pendingData = try Data(contentsOf: file)
        precondition(pendingData == combined)
        try await ack(entry)
        precondition(ids.isEmpty)
        print("pause / stable clock / no early transfers / same-ID resume / paused stop OK")
    }

    static func verifyIsolation() async throws {
        session.isReachable = false
        let old = try await start()
        recorder.stop()
        let second = try await start()
        let reads = Fixture.audioReads
        recorder.pause()
        try await ack(second)
        precondition(ids == [old.id, second.id] && recorder.isPaused)
        Fixture.refuseDelete = second.id
        precondition(!recorder.discard())
        recorder.deliverPending()
        precondition(Fixture.audioReads == reads, "offline queued items were decoded again")
        precondition(ids == [old.id, second.id] && recorder.isPaused && !session.transferred.contains(second.id))
        Fixture.refuseDelete = nil
        precondition(recorder.discard())
        precondition(ids == [old.id] && recorder.startedAt == nil && !recorder.isPaused)
        precondition(!session.transferred.contains(second.id))
        let active = try await start()
        session.isReachable = true
        try await ack(active)
        try await ack(old)
        precondition(ids == [active.id] && recorder.startedAt != nil && Fixture.lastAudio?.isRecording == true)
        precondition(recorder.discard())
        recorder.deliverPending()
        precondition(ids.isEmpty && !session.transferred.contains(active.id))
        print("failed and successful discard / delayed and active receipt isolation OK")
    }

    static func verifyOrdering() async throws {
        let first = try await start()
        recorder.stop()
        let second = try await start()
        recorder.stop()
        let current = try await start()
        recorder.pause()
        recorder.stop()
        precondition(recorder.status == .waiting)
        try await noQueueWork {
            try await ack(WatchVoiceRecording())
        }
        Fixture.refuseDelete = first.id
        try await ack(first)
        precondition(recorder.status == .waiting && ids.contains(first.id))
        Fixture.refuseDelete = nil
        try await ack(first)
        precondition(recorder.status == .waiting)
        try await noQueueWork {
            try await ack(first)
            try await ack(WatchVoiceRecording())
        }
        try await ack(current)
        precondition(recorder.status == .saved && ids == [second.id])
        try await ack(first)
        precondition(recorder.status == .saved && ids == [second.id])
        try await ack(second)
        precondition(recorder.status == .saved && ids.isEmpty)
        print("old receipt cannot claim new success / latest saved with older pending / late duplicates OK")
        let stale = try await start()
        recorder.stop()
        let discarded = try await start()
        recorder.pause()
        precondition(recorder.discard())
        precondition(recorder.status == .discarded && ids == [stale.id])
        Fixture.refuseDelete = stale.id
        try await ack(stale)
        precondition(recorder.status == .discarded && ids == [stale.id])
        Fixture.refuseDelete = nil
        try await ack(stale)
        precondition(recorder.status == .discarded)
        precondition(ids.isEmpty && !session.transferred.contains(discarded.id))
        print("late old receipt after paused discard:", recorder.status)
    }

    enum Route { case context, userInfo, message }
    static func deliver(_ payload: [String: Any], via route: Route = .context) async throws {
        switch route {
        case .context:
            session.receivedApplicationContext = payload
            recorder.session(session, didReceiveApplicationContext: payload)
        case .message:
            recorder.session(session, didReceiveMessage: payload)
        case .userInfo:
            recorder.session(session, didReceiveUserInfo: payload)
        }
        try await Task.sleep(for: .milliseconds(15))
    }

    static func verifyReceiptProbes() async throws {
        let history = (0..<256).map { _ in UUID() }
        let current = try await start()
        recorder.stop()
        func update(_ saved: [UUID], transcribing: UUID? = nil) async throws {
            let feedback = WatchVoiceFeedback(saved: saved, pending: [], needsAttention: [], transcribing: transcribing)
            try await deliver(feedback.metadata)
        }
        let before = Fixture.probes
        try await noQueueWork {
            try await update(history)
            precondition(Fixture.probes - before == 256)
            try await update(history.reversed(), transcribing: current.id)
            precondition(recorder.status == .transcribing && Fixture.probes - before == 256)
            let next = [current.id] + history.dropLast()
            Fixture.inaccessible = current.id
            try await update(next)
            precondition(Fixture.probes - before == 257)
            Fixture.inaccessible = nil
            Fixture.refuseDelete = current.id
            try await update(next)
            precondition(recorder.status == .cleanupPending && Fixture.probes - before == 258)
            Fixture.refuseDelete = nil
            try await update(next)
            try await update(next)
            precondition(recorder.status == .saved && Fixture.probes - before == 259)
        }
        precondition(ids.isEmpty)
        // A later queue scan may discover a file that was absent at first.
        // Never use the old snapshot to delete it before a new confirmation.
        let recovered = WatchVoiceRecording(id: history[0])
        try Data([1]).write(to: spool.makeRecording(recovered))
        recorder.deliverPending()
        precondition(ids == [recovered.id])
        try await update([recovered.id])
        precondition(ids.isEmpty)
        let paused = try await start()
        recorder.pause()
        try await update([paused.id])
        precondition(recorder.isPaused && ids == [paused.id])
        recorder.stop()
        precondition(ids == [paused.id])
        try await update([paused.id])
        precondition(recorder.status == .saved && ids.isEmpty)
        session.receivedApplicationContext = [:]
        print("256 historical receipts, zero repeat probes, one per new or failed ID, active take protected OK")
    }

    static func verifyFeedback() async throws {
        let first = try await start()
        recorder.stop()
        let second = try await start()
        recorder.stop()
        let current = try await start()
        recorder.stop()
        let query = WatchVoiceQuery(metadata: session.applicationContext)
        precondition(query?.ids.contains(current.id) == true)
        precondition(recorder.status == .waiting)
        let unrelated = WatchVoiceFeedback(
            saved: [UUID()], pending: [UUID()], needsAttention: [UUID()], transcribing: UUID())
        try await noQueueWork {
            try await deliver(unrelated.metadata)
            try await deliver(["kind": "unknown", "id": current.id.uuidString], via: .userInfo)
        }
        precondition(recorder.status == .waiting)
        let previous = WatchVoiceFeedback(
            saved: [], pending: [first.id, second.id], needsAttention: [first.id], transcribing: second.id)
        try await deliver(previous.metadata, via: .message)
        precondition(recorder.status == .waiting)
        let transcribing = WatchVoiceFeedback(
            saved: [], pending: [current.id], needsAttention: [], transcribing: current.id)
        try await deliver(transcribing.metadata)
        precondition(recorder.status == .transcribing && ids.contains(current.id))
        Fixture.refuseDelete = first.id
        try await ack(first)
        precondition(recorder.status == .transcribing && ids.contains(first.id))
        Fixture.refuseDelete = nil
        let failed = WatchVoiceFeedback(
            saved: [], pending: [current.id], needsAttention: [current.id], transcribing: nil)
        try await deliver(failed.metadata, via: .userInfo)
        precondition(recorder.status == .needsAttention && ids.contains(current.id))
        let saved = WatchVoiceFeedback(
            saved: [first.id, current.id], pending: [second.id], needsAttention: [second.id], transcribing: nil)
        try await deliver(saved.metadata)
        precondition(recorder.status == .saved && ids == [second.id])
        try await noQueueWork {
            try await deliver(saved.metadata)
            try await deliver(saved.metadata, via: .message)
            try await ack(current)
        }
        try await deliver(transcribing.metadata, via: .message)
        precondition(recorder.status == .saved && ids == [second.id])
        try await ack(second)
        precondition(recorder.status == .saved && ids.isEmpty)
        session.receivedApplicationContext = [:]
        print("current-only progress / attention / batched receipt / duplicate and stale feedback OK")
    }

    static func verifyActiveAndDiscarded() async throws {
        let older = try await start()
        recorder.stop()
        let paused = try await start()
        recorder.pause()
        let mixed = WatchVoiceFeedback(
            saved: [older.id, paused.id], pending: [], needsAttention: [], transcribing: nil)
        try await deliver(mixed.metadata)
        precondition(recorder.isPaused && ids == [paused.id] && !session.transferred.contains(paused.id))
        precondition(recorder.discard() && ids.isEmpty)
        let delayed = WatchVoiceFeedback(
            saved: [older.id], pending: [paused.id], needsAttention: [paused.id], transcribing: nil)
        try await deliver(delayed.metadata)
        precondition(recorder.status == .discarded && ids.isEmpty)
        session.receivedApplicationContext = [:]
        print("mixed receipt ignores active recording / discarded feedback stays dismissed OK")
    }

    static func verifyReconciliation() async throws {
        // Recreate outstanding offline work from a prior launch. Only the still-
        // missing item should be transferred, and no old status should appear.
        let previous = WatchVoiceRecording(startedAt: Date(timeIntervalSinceNow: -7200))
        let held = WatchVoiceRecording(startedAt: Date(timeIntervalSinceNow: -3600))
        let missing = WatchVoiceRecording(startedAt: Date(timeIntervalSinceNow: -10))
        for item in [previous, held, missing] {
            try Data(repeating: 9, count: 16).write(to: spool.makeRecording(item))
        }
        session.receivedApplicationContext =
            WatchVoiceFeedback(
                saved: [previous.id], pending: [held.id],
                needsAttention: [held.id], transcribing: nil
            ).metadata
        let relaunched = WatchVoiceRecorder()
        relaunched.deliverPending()
        precondition(relaunched.status == .ready && ids == [held.id, missing.id])
        precondition(!session.transferred.contains(held.id) && !session.transferred.contains(previous.id))
        precondition(session.transferred.contains(missing.id))
        let query = WatchVoiceQuery(metadata: session.applicationContext)!
        precondition(query.ids == [missing.id, held.id])
        let sends = session.sends
        relaunched.deliverPending()
        precondition(session.sends == sends)
        let done = WatchVoiceFeedback(
            saved: [held.id, missing.id], pending: [], needsAttention: [], transcribing: nil)
        session.receivedApplicationContext = done.metadata
        relaunched.deliverPending()
        precondition(relaunched.status == .ready && ids.isEmpty)
        session.receivedApplicationContext = [:]
        print("cached feedback before upload / newest-first query / no redundant transfer OK")
    }

    static func verifyTimeoutAndCleanup() async throws {
        let current = try await start()
        recorder.stop()
        let delayed = WatchVoiceFeedback(
            saved: [], pending: [current.id], needsAttention: [], transcribing: current.id,
            updatedAt: Date(timeIntervalSinceNow: -300))
        try await deliver(delayed.metadata)
        precondition(recorder.status == .awaitingResult && ids == [current.id])
        let queued = WatchVoiceFeedback(
            saved: [], pending: [current.id], needsAttention: [], transcribing: nil)
        try await deliver(queued.metadata)
        precondition(recorder.status == .received && ids == [current.id])
        let sends = session.sends
        recorder.deliverPending()
        precondition(session.sends == sends)
        let update = WatchVoiceFeedback(
            saved: [], pending: [current.id], needsAttention: [], transcribing: current.id)
        try await deliver(update.metadata)
        precondition(recorder.status == .transcribing)
        try await Task.sleep(for: .milliseconds(330))
        precondition(recorder.status == .awaitingResult && ids.contains(current.id))
        try await deliver(queued.metadata, via: .message)
        precondition(recorder.status == .awaitingResult && session.sends == sends)
        let retry = WatchVoiceFeedback(
            saved: [], pending: [current.id], needsAttention: [], transcribing: current.id)
        try await deliver(retry.metadata)
        Fixture.refuseDelete = current.id
        let done = WatchVoiceFeedback(saved: [current.id], pending: [], needsAttention: [], transcribing: nil)
        try await deliver(done.metadata)
        precondition(recorder.status == .cleanupPending && ids.contains(current.id))
        Fixture.refuseDelete = nil
        let messages = session.messages.count
        recorder.deliverPending()
        precondition(session.messages.count == messages && ids.isEmpty)
        try await Task.sleep(for: .milliseconds(320))
        precondition(recorder.status == .saved)
        session.receivedApplicationContext = [:]
        print("simulated progress timeout / cleanup retry without duplicate audio / saved state persists OK")
    }

    static func verifyReadRecovery() async throws {
        let protected = try await start()
        let file = spool.audio(for: protected.id)
        let original = try Data(contentsOf: file)
        Fixture.unreadable = protected.id
        recorder.stop()
        precondition(recorder.status == .awaitingRead && ids == [protected.id])
        precondition(!session.transferred.contains(protected.id))
        Fixture.unreadable = nil
        for _ in 0..<100 where recorder.status == .awaitingRead {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(recorder.status == .waiting && session.sent.contains(protected.id))
        let recovered = try Data(contentsOf: file)
        precondition(recovered == original)
        try await ack(protected)
        precondition(ids.isEmpty && recorder.status == .saved)

        let corrupt = try await start()
        Fixture.undecodable = corrupt.id
        recorder.stop()
        let refreshes = Fixture.scheduledRefreshes
        await recorder.retryAfterReconnect()
        recorder.deliverPending()
        precondition(Fixture.scheduledRefreshes == refreshes)
        precondition(recorder.status == .awaitingRead && ids == [corrupt.id])
        precondition(!session.transferred.contains(corrupt.id))
        let fresh = try await start()
        recorder.stop()
        precondition(!session.transferred.contains(corrupt.id) && session.sent.contains(fresh.id))
        try await ack(fresh)
        Fixture.undecodable = nil
        recorder.deliverPending()
        precondition(session.transferred.contains(corrupt.id) && ids == [corrupt.id])
        try await ack(corrupt)
        precondition(recorder.status == .saved && ids.isEmpty)

        let empty = try await start()
        try Data().write(to: spool.audio(for: empty.id))
        recorder.stop()
        precondition(recorder.status == .noSpeech && !session.transferred.contains(empty.id))
        precondition(!FileManager.default.fileExists(atPath: spool.audio(for: empty.id).path))
        print("read protection, decoder failure, bounded retry, fresh take isolation and empty clip OK")
    }

    static func verifyInterruption() async throws {
        let active = try await start()
        recorder.pause()
        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification, object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        try await Task.sleep(for: .milliseconds(15))
        precondition(recorder.isPaused && recorder.startedAt != nil)
        precondition(ids == [active.id] && !session.transferred.contains(active.id))
        print(
            "paused audio interruption; paused:", recorder.isPaused, "sent:",
            session.transferred.contains(active.id))
        precondition(recorder.resume())
        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification, object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        try await Task.sleep(for: .milliseconds(15))
        precondition(recorder.startedAt == nil && ids == [active.id] && session.transferred.contains(active.id))
        print("unpaused audio interruption still saves OK")
        Fixture.refuseDelete = active.id
        try await ack(active)
        precondition(ids == [active.id] && recorder.status == .cleanupPending)
        Fixture.refuseDelete = nil
        try await ack(active)
        precondition(ids.isEmpty && recorder.status == .saved)
        print("ack cleanup failure and retry OK")
    }

    static func verifyFailures() async throws {
        session.failInteractive = true
        let old = try await start()
        recorder.stop()
        precondition(ids == [old.id] && session.sent.contains(old.id))
        precondition(
            session.outstandingFileTransfers.contains {
                WatchVoiceRecording(metadata: $0.file.metadata)?.id == old.id
            })
        session.failInteractive = false
        Fixture.microphone = false
        recorder.begin()
        for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
        precondition(recorder.startedAt == nil && ids == [old.id])
        Fixture.microphone = true
        let entry = try await start()
        recorder.pause()
        let file = spool.audio(for: entry.id)
        let before = try Data(contentsOf: file)
        Fixture.mayRecord = false
        precondition(!recorder.resume())
        Fixture.mayRecord = true
        let after = try Data(contentsOf: file)
        precondition(before == after && ids == [old.id, entry.id])
        if recorder.startedAt != nil {
            precondition(recorder.isPaused && !session.transferred.contains(entry.id))
            recorder.stop()
        }
        precondition(session.transferred.contains(entry.id) && ids == [old.id, entry.id])
        try await ack(old)
        try await ack(entry)
        precondition(ids.isEmpty)
        print("send failure / permission denied / failed resume retain recoverable audio OK")
    }

    static func verifySetup() async throws {
        func signals() -> [WatchVoiceSignal] { session.messages.compactMap { WatchVoiceSignal.decode($0) } }
        precondition(signals().isEmpty, "normal recording should not send test signals")
        let active = try await start()
        let check = WatchVoiceFeedback(saved: [], pending: [], needsAttention: [], transcribing: nil,
                                       testUntil: Date().addingTimeInterval(60))
        try await deliver(check.metadata)
        recorder.deliverPending()
        precondition(signals().map(\.phase) == [.began])
        recorder.stop()
        precondition(signals().map(\.phase) == [.began, .ended])
        precondition(signals().allSatisfy { $0.recording.id == active.id })
        try await ack(active)
        let next = try await start()
        precondition(recorder.discard())
        precondition(signals().last?.phase == .cancelled && signals().last?.recording.id == next.id)
        let expired = WatchVoiceFeedback(saved: [], pending: [], needsAttention: [], transcribing: nil,
                                         testUntil: Date.distantPast)
        try await deliver(expired.metadata)
        _ = try await start()
        precondition(recorder.discard() && signals().count == 4)
        print("watch setup signals on late connection, stop, cancellation and expiry OK")
    }

    static func verifySwitching() async throws {
        let old = try await start()
        let now = Date()
        let active = recorder.faceStatus(at: now)
        precondition(active.quickTimer?.lowerBound == now.addingTimeInterval(-recorder.elapsed))
        precondition(active.dayTimer == nil && active.quick)
        let engine = Fixture.lastAudio!
        let starts = WatchDayStream.starts
        let stops = WatchDayStream.stops
        recorder.pause()
        try recorder.switchToDay(from: old.startedAt)
        precondition(recorder.isPaused && recorder.dayStartedAt == nil)
        let paused = recorder.faceStatus(at: now)
        precondition(paused.quickPaused == true && paused.quickTimer == nil && paused.hasQuick)
        precondition(recorder.resume())
        let later = now.addingTimeInterval(120)
        let restarted = recorder.faceStatus(at: later)
        precondition(restarted.quickTimer?.lowerBound == later.addingTimeInterval(-recorder.elapsed))
        try recorder.switchToDay(from: .distantPast)
        precondition(recorder.startedAt == old.startedAt && recorder.dayStartedAt == nil)
        let elapsed = recorder.elapsed
        try recorder.switchToDay(from: old.startedAt)
        precondition(recorder.dayStartedAt == old.startedAt && recorder.startedAt == nil)
        precondition(!recorder.faceStatus(at: now).hasQuick && recorder.faceStatus(at: now).dayTimer != nil)
        precondition(recorder.dayElapsed == elapsed && recorder.status == .ready)
        precondition(!session.transferred.contains(old.id))
        recorder.toggleDayPause()
        precondition(recorder.dayPaused && recorder.startedAt == nil)
        recorder.toggleDayPause()
        await recorder.quickCaptureGesture {}
        precondition(recorder.markedClip != nil && recorder.markedClip?.id != old.id)
        let both = recorder.faceStatus(at: Date())
        precondition(both.quickTimer?.lowerBound == recorder.markedClip?.startedAt && both.dayTimer != nil)
        await recorder.quickCaptureGesture {}
        precondition(recorder.markedClip == nil && recorder.dayStartedAt == old.startedAt)
        precondition(!recorder.faceStatus(at: now).hasQuick && recorder.faceStatus(at: now).dayTimer != nil)
        precondition(WatchDayStream.starts == starts && WatchDayStream.stops == stops)
        precondition(engine === Fixture.lastAudio && engine.isRecording && Fixture.sessionActive)
        recorder.endDay()
        let sent = session.outstandingFileTransfers.compactMap { WatchVoiceRecording(metadata: $0.file.metadata) }
            .filter { $0.id == old.id }
        // WC serializes Unix seconds. Converting twice across Date's 2001
        // reference epoch can round the original instant by a fraction of a µs.
        precondition(sent.count == 1 && sent[0].isAmbient &&
                     abs(sent[0].startedAt.timeIntervalSince(old.startedAt)) < 0.000001)
        precondition(!Fixture.sessionActive)
        try await ack(old)
        precondition(ids.isEmpty)
        print("PASS one-way promotion: original time, same microphone, ambient transfer only, gesture marks preserved")
    }

    static func main() async throws {
        try FileManager.default.createDirectory(at: Fixture.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: Fixture.root) }
        try verifyProtocol()
        try verifyFaceTimer()
        try await verifyLaunch()
        try await verifyTimeoutAndCleanup()
        let entry = try await start()
        recorder.deliverPending()
        precondition(!session.transferred.contains(entry.id))
        recorder.stop()
        precondition(session.transferred.contains(entry.id) && ids == [entry.id])
        try await ack(entry)
        precondition(ids.isEmpty)
        print("begin → stop → saved OK")
        try await verifyPauseResume()
        try await verifyIsolation()
        try await verifyOrdering()
        try await verifyFailures()
        try await verifyInterruption()
        try await verifyReceiptProbes()
        try await verifyFeedback()
        try await verifyActiveAndDiscarded()
        try await verifyReconciliation()
        try await verifyReadRecovery()
        try await verifyTaskReceipts()
        try await verifyDiscardReceipts()
        try await verifySetup()
        try await verifySwitching()
        try await verifyFaceLaunch()
        let prompts = AVAudioApplication.prompts
        recorder.startFromFace()
        precondition(recorder.presentingQuickCapture && recorder.startedAt == nil)
        recorder.startFromFace()
        for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
        let faceTake = recorder.startedAt
        precondition(recorder.presentingQuickCapture && AVAudioApplication.prompts == prompts)
        recorder.startFromFace()
        precondition(faceTake != nil && recorder.startedAt == faceTake)
        recorder.stop()
        precondition(!recorder.presentingQuickCapture)
        print("PASS face capture presents immediately, skips repeat permission and is start-only")
        let baseline = WatchDayStream.starts
        precondition(WatchDayStream.stops == baseline)
        await recorder.quickCaptureGesture { recorder.deliverPending() }
        for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
        let single = recorder.startedAt
        precondition(single != nil && Fixture.sessionActive)
        recorder.deliverPending()
        recorder.beginDay() // A late confirmation must not replace the quick capture.
        precondition(recorder.startedAt == single && !recorder.isStarting && WatchDayStream.starts == baseline + 1)
        await recorder.quickCaptureGesture { preconditionFailure("stopping should not require foreground") }
        precondition(recorder.startedAt == nil && !Fixture.sessionActive)
        print("PASS idle launch, gesture quick capture and stale day confirmation")

        recorder.beginDay()
        precondition(recorder.startingMode == .day && !recorder.presentingQuickCapture)
        for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
        let day = recorder.dayStartedAt
        precondition(day != nil && recorder.startedAt == nil)
        for _ in 0..<2 {
            recorder.begin()
            recorder.deliverPending()
            precondition(recorder.markedClip == nil)
            await recorder.quickCaptureGesture { recorder.deliverPending() }
            let id = recorder.markedClip!.id
            recorder.startFromFace()
            recorder.deliverPending()
            precondition(recorder.markedClip?.id == id)
            recorder.toggleDayPause()
            precondition(!recorder.dayPaused && recorder.dayStartedAt == day)
            await recorder.quickCaptureGesture { preconditionFailure("saving a mark should not require foreground") }
            precondition(recorder.markedClip == nil && WatchDayStream.marks.suffix(2).elementsEqual([id, nil]))
            precondition(WatchDayStream.starts == baseline + 2 && WatchDayStream.stops == baseline + 1 && Fixture.sessionActive)
        }
        recorder.toggleDayPause()
        recorder.startFromFace()
        await recorder.quickCaptureGesture { preconditionFailure("paused day must stay private") }
        precondition(recorder.markedClip == nil && recorder.dayPaused)
        recorder.toggleDayPause()
        recorder.endDay()
        precondition(WatchDayStream.stops == baseline + 2 && !Fixture.sessionActive && recorder.dayStartedAt == nil)
        print("PASS day controls never stop or restart engine on marks, paused stays private")
        try await verifyPhoneControls()
    }

    static func verifyFaceLaunch() async throws {
        let before = ids
        let starts = WatchDayStream.starts
        let prompts = AVAudioApplication.prompts
        Fixture.microphone = false
        AVAudioApplication.firstRequest = true
        recorder.startFromFace()
        precondition(recorder.presentingQuickCapture && !Fixture.sessionActive)
        for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
        precondition(!recorder.presentingQuickCapture && recorder.status == .microphoneDenied)
        precondition(AVAudioApplication.prompts == prompts + 1)
        recorder.startFromFace()
        for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
        precondition(AVAudioApplication.prompts == prompts + 1 && !recorder.presentingQuickCapture)
        Fixture.microphone = true
        Fixture.mayRecord = false
        recorder.startFromFace()
        for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
        precondition(!recorder.presentingQuickCapture && recorder.status == .failedToStart)
        Fixture.mayRecord = true
        WKApplication.mode = .background
        recorder.startFromFace()
        for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
        WKApplication.mode = .active
        precondition(!recorder.presentingQuickCapture && ids == before && WatchDayStream.starts == starts)
        // Simulate a slow route change. The UI must be able to process a
        // second tap and a background transition before activation returns.
        for mode in [WatchVoiceRecorder.StartMode.quick, .day] {
            var checked = false
            Fixture.onActivation = {
                precondition(!Thread.isMainThread)
                DispatchQueue.main.sync {
                    precondition(recorder.startingMode == mode && recorder.startedAt == nil)
                    recorder.startFromFace()
                    precondition(recorder.startingMode == mode)
                    WKApplication.mode = .background
                    checked = true
                }
            }
            if mode == .quick { recorder.startFromFace() } else { recorder.beginDay() }
            for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
            Fixture.onActivation = nil
            WKApplication.mode = .active
            precondition(checked && !recorder.isStarting && !Fixture.sessionActive)
            precondition(ids == before && WatchDayStream.starts == starts)
        }
        print("PASS startup keeps UI responsive and releases the route on backgrounding")
        print("PASS first permission, denial, failed microphone and background never show a live take")
    }

    static func verifyPhoneControls() async throws {
        session.isReachable = true
        recorder.beginDay()
        for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
        let active = WatchDayState.decode(session.applicationContext)!
        let engine = Fixture.lastAudio!
        precondition(active.phase == .recording && engine.sink == nil)
        func send(_ action: WatchDayRequest.Action, _ when: Date = Date(), via: Route = .message) async throws {
            try await deliver(WatchDayRequest(session: active.session, action: action, sent: when).metadata, via: via)
        }
        try await send(.listen, .distantPast)
        precondition(engine.sink == nil)
        try await send(.listen, via: .context)
        precondition(engine.sink != nil && engine.previewEnd.timeIntervalSinceNow > 10)
        try await send(.pause, via: .context) // Never replay a queued control.
        try await send(.stop, Date(timeIntervalSinceNow: -30))
        precondition(!recorder.dayPaused && engine.isRecording)
        WKApplication.mode = .background
        let stale = WatchDayRequest(session: active.session, action: .stop, sent: Date(timeIntervalSinceNow: 1),
                                     phaseID: active.phaseID, commandID: UUID())
        let pause = WatchDayRequest(session: active.session, action: .pause, phaseID: active.phaseID, commandID: UUID())
        session.reply = pause.metadata.merging(["watching": true]) { old, _ in old }
        engine.sink?(WatchVoiceRecording(isAmbient: true), 0, Data(repeating: 0, count: 34))
        try await Task.sleep(for: .milliseconds(25))
        precondition(recorder.dayPaused && engine.sink == nil && WatchDayState.decode(session.applicationContext)?.phase == .paused)
        try await deliver(pause.metadata, via: .message)
        precondition(recorder.dayPaused)
        func fetch(_ action: WatchDayRequest.Action) async throws {
            let state = WatchDayState.decode(session.applicationContext)!
            let request = WatchDayRequest(session: active.session, action: action, markID: state.markID,
                                          phaseID: state.phaseID, commandID: UUID())
            session.reply = request.metadata
            let ticket = request.invitation!
            try await deliver(ticket.metadata)
            try await deliver(ticket.metadata)
            let callbacks = session.messages.filter { WatchDayInvitation.decode($0) == ticket }
            precondition(callbacks.count == 1)
            session.reply = nil
        }
        try await fetch(.resume)
        precondition(!recorder.dayPaused && engine.isRecording && engine.sink == nil)
        try await deliver(stale.metadata, via: .message)
        precondition(engine.isRecording)
        try await fetch(.beginMark)
        precondition(recorder.markedClip != nil && engine.sink == nil)
        try await fetch(.saveMark)
        precondition(recorder.markedClip == nil && engine.isRecording && engine.sink == nil)
        print("PASS watch face: audio reply pauses, on-demand callback resumes, marks and saves, old phase rejected")
        WKApplication.mode = .active
        try await send(.beginMark)
        let markID = recorder.markedClip!.id
        try await send(.beginMark)
        try await send(.stop)
        try await send(.saveMark)
        precondition(recorder.markedClip?.id == markID && engine.isRecording && engine.sink == nil)
        precondition(WatchDayState.decode(session.applicationContext)?.phase == .marked)
        try await deliver(WatchDayRequest(session: active.session, action: .saveMark, markID: markID).metadata, via: .message)
        precondition(recorder.markedClip == nil && engine.isRecording)
        recorder.toggleMark()
        try await deliver(WatchDayRequest(session: active.session, action: .saveMark, markID: markID).metadata, via: .message)
        precondition(recorder.markedClip != nil && recorder.markedClip?.id != markID)
        recorder.toggleMark()
        print("PASS remote mark and save use current mark ID, duplicate and stale commands cannot change another take")
        try await send(.leave)
        precondition(engine.sink == nil && engine.isRecording)
        try await send(.listen)
        session.failInteractive = true
        for offset in 1...3 {
            engine.sink?(WatchVoiceRecording(isAmbient: true), offset, Data(repeating: 0, count: 34))
            try await Task.sleep(for: .milliseconds(15))
        }
        precondition(engine.sink == nil && engine.isRecording)
        session.failInteractive = false
        try await send(.listen)
        precondition(engine.sink != nil && engine.isRecording)
        print("PASS temporary radio errors resume on a fresh phone lease without restarting the recording")
        engine.sink?(WatchVoiceRecording(isAmbient: true), 0, Data())
        try await Task.sleep(for: .milliseconds(15))
        try await send(.listen)
        precondition(engine.sink == nil && engine.isRecording)
        precondition(WatchDayState.decode(session.applicationContext)?.previewUnavailable == true)
        print("PASS one preview failure blocks repeated encoding without interrupting the archive")
        WKApplication.mode = .background
        let expired = WatchDayInvitation(session: active.session, id: UUID(), sent: Date(timeIntervalSinceNow: -12))
        let count = session.messages.count
        try await deliver(expired.metadata)
        precondition(session.messages.count == count && engine.isRecording)
        try await fetch(.stop)
        precondition(!engine.isRecording && WatchDayState.decode(session.applicationContext)?.phase == .ended)
        WKApplication.mode = .active
        recorder.beginDay()
        for _ in 0..<100 where recorder.isStarting { try await Task.sleep(for: .milliseconds(1)) }
        try await send(.stop)
        precondition(recorder.dayStartedAt != nil && Fixture.lastAudio?.isRecording == true)
        recorder.endDay()
        print("PASS watch: expiring preview, session-only controls, duplicate pause, protected marks and delayed stop")
    }
}

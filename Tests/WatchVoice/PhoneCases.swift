import Foundation
import AVFoundation

private final class PreviewDictation: DayLocalSpeech {
    var update: (@MainActor @Sendable (String) -> Void)?
    var failure: (@MainActor @Sendable () -> Void)?
    var frames = 0
    var cancelled = false

    func append(_ buffer: AVAudioPCMBuffer) { frames += Int(buffer.frameLength) }
    func cancel() { cancelled = true }
}

@main @MainActor struct VoicePhoneTests {
    static func verifyHybrid(_ state: WatchDayState) async throws {
        let dictation = PreviewDictation()
        var calls = 0
        var lease: UUID?
        var sizes: [Int] = []
        let live = PhoneDayLive(configuration: { CaptureModelConfig(provider: .deepSeek) },
                                makeSpeech: { dictation.update = $0; dictation.failure = $1; return dictation },
                                transcribe: { _, pcm in
            calls += 1
            sizes.append(pcm.count)
            return "蓝色的按钮用来暂停录音。"
        })
        live.send = { lease = $0.previewID }
        live.receive(state)
        live.setWatching(true)
        let clip = WatchVoiceRecording(startedAt: state.start, isAmbient: true)
        func packet(_ offset: Int, quiet: Bool = false) -> WatchDayPacket {
            .init(session: state.session, clip: clip.id, start: clip.startedAt, offset: offset,
                  bytes: Data(repeating: quiet ? 0 : 0x33, count: 6800), previewID: lease!)
        }
        precondition(live.status(at: Date()) == "正在连接手表")
        precondition(live.accept(packet(1, quiet: true)) && live.status(at: Date()) == "正在收音")
        precondition(live.accept(packet(2)))
        precondition(live.controlsAvailable(at: .now))
        precondition(!live.controlsAvailable(at: Date(timeIntervalSinceNow: 4)))
        dictation.update?("蓝色的按纽")
        precondition(live.lines.last?.text == "蓝色的按纽" && calls == 0 && !live.correcting)
        precondition(live.status(at: Date()) == "正在识别")
        precondition(live.accept(packet(3)) && live.correcting)
        dictation.update?("蓝色的按纽用来暂停录音。下面还有一句。")
        precondition(live.lines.last!.text.hasSuffix("下面还有一句。") && calls == 0)
        try await Task.sleep(for: .milliseconds(20))
        precondition(calls == 1 && sizes == [51200] && dictation.frames == 38400 && !live.correcting)
        precondition(live.lines.last?.text == "蓝色的按钮用来暂停录音。下面还有一句。")
        dictation.update?("蓝色的按纽用来暂停录音。下一句话继续变长。")
        precondition(live.lines.last?.text == "蓝色的按钮用来暂停录音。下一句话继续变长。")
        precondition(live.status(at: Date(timeIntervalSinceNow: 6)) == "实时连接中断")
        let obsolete = dictation.update
        live.setWatching(false)
        obsolete?("迟到的错误结果")
        precondition(dictation.cancelled && lease == nil)
        let archive = "之前的内容。蓝色的按纽用来暂停录音。最后的记录。"
        let corrected = live.revised(clip.id, original: archive)
        precondition(corrected == "之前的内容。蓝色的按钮用来暂停录音。最后的记录。")
        precondition(live.revised(clip.id, original: "") == "蓝色的按钮用来暂停录音。")
        precondition(live.revised(UUID(), original: archive) == archive)
        precondition(live.revised(clip.id, original: "完全无关的话题") == "完全无关的话题")
        live.complete(clip, text: corrected)
        precondition(live.lines.last?.text == corrected && live.lines.last?.final == true)
        live.forget(clip.id)
        precondition(live.revised(clip.id, original: archive) == archive)
        print("PASS local first, correction with growing tail, archive prefix/suffix, session isolation, stale callback, release and connection state")
    }

    static func verifyEngines() async throws {
        typealias Link = PhoneWatchVoiceInbox.Connection
        precondition(Link.paired.ready && Link.live.ready && !Link.unpaired.ready && !Link.checking.ready)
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
        typealias Failure = PhoneWatchVoiceInbox.TranscriptionError
        for pair: (Failure, Failure) in [(.unavailable, .empty), (.empty, .unavailable), (.timeout, .empty),
                                        (.empty, .timeout), (.empty, .empty)] {
            do {
                _ = try await PhoneWatchVoiceInbox.recognize(primaryLimit: 1, fallbackLimit: 1,
                    primary: { throw pair.0 }, fallback: { throw pair.1 })
                preconditionFailure("both recognizers failed")
            } catch let error as Failure {
                precondition((error == .empty) == (pair.0 == .empty && pair.1 == .empty))
            }
        }
        let digits = try await PhoneWatchVoiceInbox.recognize(primaryLimit: 1, fallbackLimit: 1,
            primary: { "……" }, fallback: { "007" })
        precondition(digits == "007")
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

    static func verifyFullSegment(_ inbox: PhoneWatchVoiceInbox, _ sync: FixtureSync) async throws {
        let spool = WatchVoiceSpool.local
        func create(_ entry: WatchVoiceRecording, silent: Bool = false) throws {
            let url = try spool.makeRecording(entry)
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000
            ])
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48000)!
            buffer.frameLength = buffer.frameCapacity
            for i in 0..<48000 { buffer.floatChannelData![0][i] = silent ? 0 : 0.1 * sin(Float(i) * 0.1) }
            try file.write(from: buffer)
        }
        var config = CaptureModelConfig(provider: .deepSeek)
        var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as! [String: Any]
        fields["approvalID"] = UUID().uuidString
        let data = try JSONSerialization.data(withJSONObject: fields)
        config = try JSONDecoder().decode(CaptureModelConfig.self, from: data)
        Fixture.prefs.set(data, forKey: "com.neven.suishouinbox.capture-model.v1.deepSeek")
        CaptureModelPreferences.select(config, in: Fixture.prefs)
        defer { CaptureModelPreferences.select(nil, in: Fixture.prefs) }
        let old = WatchVoiceRecording(startedAt: .now.addingTimeInterval(-10), isAmbient: true)
        CaptureModelPreferences.enableDaySpeech(for: config, in: Fixture.prefs)
        let fresh = WatchVoiceRecording(isAmbient: true)
        let note = WatchVoiceRecording()
        let silent = WatchVoiceRecording(isAmbient: true)
        try create(old)
        try create(note)
        try create(fresh)
        try create(silent, silent: true)
        Fixture.blank.insert(silent.id)
        sync.diaryScope = nil
        inbox.resumePending()
        try await complete(inbox)
        precondition(Fixture.uploads == 1 && !Fixture.attempts.contains(fresh.id))
        precondition(Fixture.attempts.contains(old.id) && Fixture.attempts.contains(note.id))
        precondition(spool.pending().map(\.id) == [fresh.id])
        sync.diaryScope = "synthetic"
        inbox.retry(fresh.id)
        try await complete(inbox)
        precondition(sync.lines.last?.sentence == "今天确认了蓝色按钮的用途" && Fixture.uploads == 1)
        let fallback = WatchVoiceRecording(isAmbient: true)
        try create(fallback)
        Fixture.rejectSegment = true
        Fixture.transcripts[fallback.id] = "我今天参加了产品会议。"
        inbox.resumePending()
        try await complete(inbox)
        precondition(Fixture.uploads == 2 && Fixture.attempts.contains(fallback.id))
        precondition(sync.lines.last?.sentence == "我今天参加了产品会议" && spool.pending().isEmpty)
        print("PASS full AAC segment, consent cutoff, silence, single note exclusion, single upload on diary retry, local fallback")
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
        precondition(inbox.pendingItems.count == 7 && inbox.issueLabel(for: entries[2].id) == "转写超时")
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
        precondition(second.pendingItems.allSatisfy { second.issueLabel(for: $0.id) == "转写超时" })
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

        // Old versions stopped trying after the second empty. Recheck both
        // engines rather than deleting possibly recoverable clips on upgrade.
        let stale = WatchVoiceRecording(startedAt: .distantPast)
        let recoveredVoice = WatchVoiceRecording()
        try insert(stale)
        try insert(recoveredVoice)
        Fixture.blank.insert(stale.id)
        struct Prior: Encodable {
            let reason = "empty"
            let after = Date.distantFuture
            let emptyAttempts = 2
        }
        let key = "watchVoice.retries.v1"
        Fixture.prefs.set(try JSONEncoder().encode([stale.id: Prior(), recoveredVoice.id: Prior()]), forKey: key)
        let third = PhoneWatchVoiceInbox(store: store, sync: sync)
        third.resumePending()
        try await complete(third)
        precondition(third.pendingCount == 0 && Fixture.attempts.count == 17)
        precondition(store.hasProcessed(recoveredVoice.id) && !store.hasProcessed(stale.id))
        precondition(spool.pending().isEmpty && third.status == "暂无待处理的录音")
        precondition(wc.updates.last?.discarded?.contains(stale.id) == true)
        precondition(!wc.updates.contains { $0.saved.contains(stale.id) })
        precondition(wc.messages.contains { WatchVoiceRecording.discardedID($0) == stale.id })
        precondition(wc.outstandingUserInfoTransfers.contains { WatchVoiceRecording.discardedID($0.userInfo) == stale.id })
        print("PASS legacy blank retries rechecked, real text recovered and verified empty discarded")

        let unused = WatchVoiceRecording()
        try insert(unused)
        Fixture.failing.insert(unused.id)
        wc.activationState = .inactive
        third.resumePending()
        try await complete(third)
        let syncCount = sync.requests
        let recordCount = store.records.count
        precondition(third.pendingCount == 1 && third.issueLabel(for: unused.id) == "转写超时")
        precondition(!third.discard(UUID()) && third.discard(unused.id) && !third.discard(unused.id))
        precondition(third.pendingCount == 0 && spool.pending().isEmpty)
        precondition(store.records.count == recordCount && sync.requests == syncCount)
        Fixture.failing.removeAll()
        Fixture.blank.removeAll()
        wc.activationState = .activated
        let restarted = PhoneWatchVoiceInbox(store: store, sync: sync)
        restarted.session(wc, didReceiveApplicationContext: WatchVoiceQuery(ids: [stale.id, unused.id]).metadata)
        try await complete(restarted)
        precondition(Set(wc.updates.last!.discarded ?? []) == [stale.id, unused.id])
        precondition(wc.updates.last!.pending.isEmpty && wc.updates.last!.needsAttention.isEmpty)
        precondition(wc.updates.last?.noSpeech == [stale.id])
        precondition(wc.messages.contains { WatchVoiceRecording.discardedID($0) == stale.id && $0["noSpeech"] as? Bool == true })
        let attempts = Fixture.attempts.count
        var packet = unused.metadata
        packet["audio"] = Data([2])
        restarted.session(wc, didReceiveMessage: packet)
        let lateFile = WCSessionFile()
        lateFile.fileURL = Fixture.base.appendingPathComponent("duplicate.m4a")
        try Data([1]).write(to: lateFile.fileURL)
        lateFile.metadata = stale.metadata
        restarted.session(wc, didReceive: lateFile)
        try await complete(restarted)
        precondition(restarted.lastOutcome == nil && restarted.pendingCount == 0 && spool.pending().isEmpty)
        precondition(Fixture.attempts.count == attempts && sync.requests == syncCount && store.records.count == recordCount)
        precondition(wc.messages.contains { WatchVoiceRecording.discardedID($0) == unused.id })
        precondition(!wc.updates.contains { $0.saved.contains(unused.id) })
        print("PASS offline manual delete, replay after restart and duplicate channels do not restore a recording")

        let active = WatchVoiceRecording()
        let queued = WatchVoiceRecording(startedAt: active.startedAt.addingTimeInterval(-1))
        try insert(active)
        try insert(queued)
        Fixture.whileRecognizing = { id in
            precondition(id == active.id && !restarted.discard(id))
            precondition(restarted.discard(queued.id))
        }
        restarted.resumePending()
        try await complete(restarted)
        Fixture.whileRecognizing = nil
        precondition(store.hasProcessed(active.id) && !store.hasProcessed(queued.id) && spool.pending().isEmpty)
        precondition(Fixture.attempts.count == attempts + 1 && !Fixture.attempts.contains(queued.id))
        print("PASS in-progress take protected, deleting another queued take prevents processing")

        for empty in [false, true] {
            let blocked = WatchVoiceRecording()
            try insert(blocked)
            if empty { Fixture.blank.insert(blocked.id) }
            Fixture.refuseDelete = blocked.id
            restarted.resumePending()
            try await complete(restarted)
            precondition(restarted.pendingCount == 0 && spool.pending().map(\.id) == [blocked.id])
            precondition(store.hasProcessed(blocked.id) != empty && wc.updates.last!.pending.isEmpty)
            let before = Fixture.attempts.count
            Fixture.refuseDelete = nil
            restarted.retryPending()
            try await complete(restarted)
            precondition(spool.pending().isEmpty && Fixture.attempts.count == before)
        }
        print("PASS cleanup retries stay out of the UI and never re-transcribe a saved or discarded item")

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

        restarted.beginRecordingTest()
        precondition(wc.updates.last?.testUntil != nil)
        let take = WatchVoiceRecording()
        func tell(_ phase: WatchVoiceSignal.Phase) async throws {
            restarted.session(wc, didReceiveMessage: WatchVoiceSignal(recording: take, phase: phase).metadata)
            try await complete(restarted)
        }
        let late = WatchVoiceRecording(startedAt: .distantPast)
        try insert(late)
        restarted.resumePending()
        try await complete(restarted)
        precondition(restarted.recordingTest?.stage == .waiting)
        try await tell(.began)
        precondition(restarted.recordingTest?.stage == .recording)
        try await tell(.ended)
        try await tell(.began)
        precondition(restarted.recordingTest?.stage == .transferring)
        let unrelated = WatchVoiceRecording()
        try insert(unrelated)
        restarted.resumePending()
        try await complete(restarted)
        precondition(restarted.recordingTest?.stage == .transferring)
        try insert(take)
        Fixture.transcripts[take.id] = command
        restarted.resumePending()
        try await complete(restarted)
        precondition(restarted.recordingTest?.stage == .savedTask && store.hasProcessed(take.id))
        precondition(restarted.trialTranscript == command, "Keep the spoken date and wording")
        try await tell(.ended)
        precondition(restarted.recordingTest?.stage == .savedTask)
        restarted.beginRecordingTest()
        precondition(restarted.trialTranscript == nil)
        let noteTrial = WatchVoiceRecording()
        let fullText = "今天阳光很好。\n窗台的薄荷发芽了。"
        Fixture.transcripts[noteTrial.id] = fullText
        try insert(noteTrial)
        restarted.resumePending()
        try await complete(restarted)
        precondition(restarted.recordingTest?.stage == .savedNote && restarted.trialTranscript == fullText)
        restarted.beginRecordingTest()
        let blank = WatchVoiceRecording()
        Fixture.blank.insert(blank.id)
        try insert(blank)
        restarted.resumePending()
        try await complete(restarted)
        precondition(restarted.recordingTest?.stage == .empty && !store.hasProcessed(blank.id))
        precondition(restarted.trialTranscript == nil && wc.updates.last?.noSpeech?.contains(blank.id) == true)
        restarted.endRecordingTest()
        try await tell(.began)
        precondition(restarted.recordingTest == nil && wc.updates.last?.testUntil == nil)
        let summary = restarted.review(.init())
        precondition(summary.count == wc.updates.last?.todayCount)
        precondition(summary.rows.first?.text == fullText && summary.rows.first?.task == false)
        precondition(summary.rows.contains { $0.task && $0.id == take.id })
        precondition(!summary.rows.contains { $0.id == late.id || $0.id == old || $0.id == blank.id })
        let detail = WatchReviewRequest(id: take.id)
        let decoded = WatchReviewRequest.decode(detail.metadata)!
        precondition(WatchReviewPage.decode(restarted.review(decoded).metadata)?.rows.first?.text == command)
        precondition(restarted.review(.init(id: old)).rows.isEmpty)
        precondition(restarted.review(.init(id: late.id)).rows.isEmpty)
        precondition(WatchReviewRequest.decode(WatchReviewRequest(offset: -1).metadata) == nil)
        print("PASS on-demand review scoped to today’s saved watch captures and original task wording")
        print("PASS setup trial binds one fresh ID and ignores replay, late arrivals and empty results")

        precondition(DayRecordingDigest.entries("我明天把验证码发给你。我负责联系 123456789。", at: recorded).isEmpty)
        let ambient = WatchVoiceRecording(isAmbient: true)
        let marked = WatchVoiceRecording(startedAt: recorded)
        let activeCount = store.records.count
        Fixture.transcripts[ambient.id] = "我明天把报价发给客户。我明天把报价发给客户。"
        Fixture.transcripts[marked.id] = command
        try insert(ambient)
        try insert(marked)
        sync.diaryScope = nil
        restarted.beginRecordingTest()
        restarted.resumePending()
        try await complete(restarted)
        precondition(Fixture.attempts.suffix(2).elementsEqual([marked.id, ambient.id]))
        precondition(store.records.count == activeCount + 1 && store.hasProcessed(marked.id))
        precondition(restarted.pendingItems.first?.id == ambient.id && restarted.recordingTest?.recordingID == nil)
        sync.diaryScope = "synthetic"
        restarted.retry(ambient.id)
        try await complete(restarted)
        precondition(sync.lines.count == 1 && sync.lines.first?.suggestedTask == true && spool.pending().isEmpty)
        let ambientAttempts = Fixture.attempts.count
        try insert(ambient)
        let afterDay = PhoneWatchVoiceInbox(store: store, sync: sync)
        afterDay.resumePending()
        try await complete(afterDay)
        precondition(Fixture.attempts.count == ambientAttempts && !store.hasProcessed(ambient.id) && spool.pending().isEmpty)
        precondition(wc.updates.last?.saved.contains(ambient.id) == true)
        print("PASS mark priority, no ambient captures, diary retry, cleanup and replay after restart")

        let live = afterDay.dayLive
        let start = Date(timeIntervalSinceNow: -120)
        let running = WatchDayState(session: UUID(), start: start, elapsed: 120, phase: .recording, limited: false)
        let early = WatchVoiceRecording(startedAt: start, isAmbient: true)
        let later = WatchVoiceRecording(startedAt: start.addingTimeInterval(61), isAmbient: true)
        wc.isReachable = true
        afterDay.session(wc, didReceiveMessage: running.metadata)
        try await Task.sleep(for: .milliseconds(20))
        precondition(live.state?.session == running.session && !live.watching && live.lines.isEmpty)
        live.link(true)
        live.setWatching(true)
        precondition(WatchDayRequest.decode(wc.messages.last!)?.action == .listen)
        let previewPacket = WatchDayPacket(session: running.session, clip: later.id, start: later.startedAt,
                                    offset: 1, bytes: Data(repeating: 0, count: 340))
        precondition(WatchVoiceRecording(metadata: previewPacket.metadata) == nil)
        precondition(live.accept(previewPacket))
        live.complete(later, text: "稍后的内容")
        live.complete(early, text: "断线后补到的原文")
        live.complete(early, text: "断线后补到的原文")
        live.complete(marked, text: "单次录音")
        precondition(live.accept(previewPacket))
        precondition(live.lines.map(\.id) == [early.id, later.id] && live.lines.allSatisfy(\.final))
        live.setWatching(false)
        precondition(!live.accept(previewPacket) && WatchDayRequest.decode(wc.messages.last!)?.action == .leave)
        func ask(_ message: [String: Any]) async -> [String: Any] {
            await withCheckedContinuation { continuation in
                afterDay.session(wc, didReceiveMessage: message) { continuation.resume(returning: $0) }
            }
        }
        wc.isReachable = false
        live.link(false)
        precondition(!live.controlsAvailable(at: .now))
        let sent = wc.messages.count
        live.control(.stop)
        let abandoned = live.pendingControl!
        let firstInvitation = WatchDayInvitation.decode(wc.applicationContext)!
        precondition(live.pending == .stop && live.state?.phase == .recording)
        precondition(firstInvitation == abandoned.invitation)
        // The last preview unsubscribe coexists with a ticket, never a stop action.
        precondition(WatchDayRequest.decode(wc.applicationContext)?.action == .leave)
        live.commandFailed(abandoned)
        precondition(live.issue != nil && live.pending == nil && live.state?.phase == .recording)
        live.setWatching(true, panel: true)
        live.control(.pause)
        let oldReply = await ask(firstInvitation.metadata)
        precondition(oldReply.isEmpty)
        let packetReply = await ask(previewPacket.metadata)
        precondition(WatchDayRequest.decode(packetReply)?.action == .pause)
        let pause = live.pendingControl!
        live.commandFailed(abandoned)
        precondition(live.pending == .pause && live.state?.phase == .recording)
        live.receive(.init(session: running.session, start: start, elapsed: 121, phase: .paused, limited: false))
        precondition(live.pending == nil && live.state?.phase == .paused)
        let afterPause = await ask(pause.invitation!.metadata)
        precondition(afterPause.isEmpty)
        live.control(.resume)
        let resumeInvitation = WatchDayInvitation.decode(wc.applicationContext)!
        let resumeReply = await ask(resumeInvitation.metadata)
        precondition(WatchDayRequest.decode(resumeReply)?.action == .resume && live.state?.phase == .paused)
        precondition(wc.messages.count == sent)
        live.setWatching(false, panel: true)
        wc.isReachable = true
        live.link(true)
        precondition(WatchDayRequest.decode(wc.messages.last!)?.invitation == resumeInvitation)
        live.setWatching(true)
        print("PASS phone: unreachable controls via audio reply and silent wake, old ticket discarded, link recovery reuses ID")
        let beforeLimited = wc.messages.count
        live.renew()
        live.receive(.init(session: running.session, start: start, elapsed: 122, phase: .recording, limited: true))
        live.renew()
        precondition(wc.messages.count == beforeLimited && !live.accept(previewPacket))
        live.setWatching(false)
        live.receive(.init(session: running.session, start: start, elapsed: 122, phase: .ended, limited: false))
        live.receive(running)
        precondition(live.state?.phase == .ended && live.lines.isEmpty)
        print("PASS phone: activate only on view, delayed originals ordered once, marks excluded, controls await ack, ended state terminal")

        var requests = [WatchDayRequest]()
        var sizes = [Int]()
        var hold = false
        let cloud = PhoneDayLive(configuration: { CaptureModelConfig(provider: .deepSeek) },
                                 makeSpeech: { _, _ in PreviewDictation() }, transcribe: { _, pcm in
            sizes.append(pcm.count)
            if hold {
                try? await Task.sleep(for: .seconds(2))
                return "迟到的文字"
            }
            return sizes.count == 1 ? "蓝色" : "蓝色气球"
        })
        cloud.send = { requests.append($0) }
        cloud.receive(running)
        cloud.setWatching(true)
        let firstVisit = requests.last!.previewID!
        let cloudClip = UUID()
        func asrPacket(_ n: Int, _ token: UUID, silence: Bool = false) -> WatchDayPacket {
            let value = WatchDayPacket(session: running.session, clip: cloudClip, start: start, offset: n,
                                       bytes: Data(repeating: silence ? 0 : 0x33, count: 11900), previewID: token)
            return WatchDayPacket.decode(value.metadata)!
        }
        precondition(cloud.accept(asrPacket(1, firstVisit, silence: true)))
        precondition(cloud.accept(asrPacket(2, firstVisit)))
        try await Task.sleep(for: .milliseconds(15))
        precondition(cloud.accept(asrPacket(3, firstVisit)))
        try await Task.sleep(for: .milliseconds(15))
        precondition(cloud.lines.map(\.text) == ["蓝色气球"] && sizes == [44800, 89600])
        hold = true
        precondition(cloud.accept(asrPacket(4, firstVisit)))
        try await Task.sleep(for: .milliseconds(15))
        precondition(cloud.accept(asrPacket(5, firstVisit)))
        cloud.setWatching(false)
        precondition(requests.last?.action == .leave && !cloud.accept(asrPacket(6, firstVisit)))
        cloud.setWatching(true)
        precondition(requests.last!.previewID != firstVisit && cloud.accept(asrPacket(7, firstVisit)))
        try await Task.sleep(for: .milliseconds(15))
        precondition(cloud.lines.map(\.text) == ["蓝色气球"] && sizes.count == 3)
        cloud.setWatching(false)
        hold = false
        cloud.setWatching(true, panel: true)
        let panelID = requests.last!.previewID!
        precondition(cloud.cloud == nil && cloud.panelPreview && cloud.accept(asrPacket(8, panelID)))
        try await Task.sleep(for: .milliseconds(15))
        precondition(sizes.count == 3)
        cloud.setWatching(true)
        cloud.setWatching(false, panel: true)
        precondition(cloud.watching && !cloud.panelPreview && cloud.cloud != nil && requests.last!.previewID != panelID)
        precondition(cloud.accept(asrPacket(9, panelID)) && sizes.count == 3)
        cloud.setWatching(false)
        precondition(requests.last?.action == .leave && !cloud.accept(asrPacket(10, panelID)))
        print("PASS panel stays local, no stale preview upload, full transcript owns new lease, close stops high frequency audio")
        let local = PreviewDictation()
        let failing = PhoneDayLive(configuration: { CaptureModelConfig(provider: .deepSeek) },
                                   makeSpeech: { local.update = $0; local.failure = $1; return local },
                                   transcribe: { _, _ in throw URLError(.timedOut) })
        failing.send = { requests.append($0) }
        failing.receive(running)
        failing.setWatching(true)
        precondition(failing.accept(asrPacket(1, requests.last!.previewID!)))
        try await Task.sleep(for: .milliseconds(15))
        failing.renew()
        precondition(!failing.unavailable && failing.cloudFailed && requests.last?.action == .listen)
        local.update?("网络超时时继续出字")
        precondition(failing.lines.last?.text == "网络超时时继续出字")
        local.failure?()
        precondition(failing.unavailable && requests.last?.action == .leave)
        print("PASS live ASR: silent audio excluded, partial replacement, old lease rejection, late cancellation, independent fallback")
        try await verifyHybrid(running)
        try await verifyFullSegment(afterDay, sync)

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

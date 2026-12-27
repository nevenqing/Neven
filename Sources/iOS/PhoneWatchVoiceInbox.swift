import AVFoundation
import BackgroundTasks
import Combine
import Speech
import SwiftUI
import UIKit
import WatchConnectivity

@MainActor
final class PhoneWatchVoiceInbox: NSObject, ObservableObject, WCSessionDelegate {
    static let processingIdentifier = "com.neven.suishouinbox.ios.watch-voice"

    // Finished transfers may still need local file cleanup; they are never
    // recordings the user needs to listen to or retry.
    private var workItems: [WatchVoiceRecording] = []
    @Published private(set) var pendingItems: [WatchVoiceRecording] = []
    @Published private(set) var activeID: UUID?
    var pendingCount: Int { pendingItems.count }
    private static let idle = "暂无待处理的录音"
    @Published private(set) var status = PhoneWatchVoiceInbox.idle
    @Published private(set) var isProcessing = false
    struct Outcome: Equatable {
        let id = UUID()
        let saved: Bool
        let isTask: Bool
    }
    @Published private(set) var lastOutcome: Outcome?

    enum Connection: String {
        case checking = "正在检查连接", unsupported = "不支持配对", unpaired = "尚未配对"
        case missing = "手表端未安装", paired = "已配对", live = "已连接"
        var ready: Bool { self == .paired || self == .live }
    }
    @Published private(set) var watchLink: Connection = .checking
    let dayLive = PhoneDayLive()
    private var subscription: WatchDayRequest?

    private var invited: UUID?

    // The watch may be streaming to us while iOS reports it unreachable.
    // Prefer a direct message or an existing packet's reply. If neither works,
    // request one short-lived callback, including while paused or marking.
    private func requestDay(_ request: WatchDayRequest) {
        guard connection.activationState == .activated else { dayLive.commandFailed(request); return }
        if request.action.subscription {
            let changed = subscription?.action != request.action || subscription?.session != request.session ||
                subscription?.previewID != request.previewID
            subscription = request
            if changed || !connection.isReachable { publishFeedback(force: true) }
        } else if let ticket = request.invitation {
            guard ticket.expires > Date(), dayLive.pendingControl?.commandID == ticket.id else { return }
            let streaming = (dayLive.lastPacket?.timeIntervalSinceNow ?? -10) > -1.5
            if !connection.isReachable && !streaming {
                inviteWatch(ticket)
            } else {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(850))
                    self?.inviteWatch(ticket)
                }
            }
        }
        guard connection.isReachable else { return }
        connection.sendMessage(request.metadata, replyHandler: nil) { [weak self] _ in
            guard let ticket = request.invitation else { return }
            Task { @MainActor in self?.inviteWatch(ticket) }
        }
    }

    private func inviteWatch(_ ticket: WatchDayInvitation) {
        guard ticket.id != invited, ticket.expires > Date(),
              dayLive.pendingControl?.invitation == ticket else { return }
        invited = ticket.id
        publishFeedback(force: true)
    }

    private func controlReply(for session: UUID, ticket: WatchDayInvitation? = nil) -> [String: Any] {
        guard let command = dayLive.pendingControl, let state = dayLive.state,
              session == command.session, ticket == nil || command.invitation == ticket,
              command.accepts(state, after: .distantPast, now: Date()) else { return [:] }
        return command.metadata
    }

    func checkLink() {
        #if os(iOS)
        if !WCSession.isSupported() { watchLink = .unsupported }
        else if connection.activationState != .activated { watchLink = .checking }
        else if !connection.isPaired { watchLink = .unpaired }
        else if !connection.isWatchAppInstalled { watchLink = .missing }
        else { watchLink = connection.isReachable ? .live : .paired }
        #endif
    }

    struct RecordingTest: Equatable {
        enum Stage: Equatable {
            case waiting, recording, transferring, transcribing, savedTask, savedNote
            case empty, cancelled, denied, failed, retry
        }
        let start: Date
        var until: Date { start.addingTimeInterval(180) }
        var recordingID: UUID?
        var stage: Stage = .waiting

        mutating func observe(_ entry: WatchVoiceRecording, _ next: Stage) {
            guard !entry.isAmbient, entry.startedAt >= start, entry.startedAt <= until,
                  entry.startedAt <= Date().addingTimeInterval(2),
                  recordingID == nil || recordingID == entry.id else { return }
            switch stage {
            case .waiting: break
            case .recording: guard next != .recording else { return }
            case .transferring, .retry: guard next != .recording && next != .transferring else { return }
            case .transcribing: guard [.savedNote, .savedTask, .empty, .retry].contains(next) else { return }
            default: return
            }
            recordingID = entry.id
            stage = next
        }
    }
    @Published private(set) var recordingTest: RecordingTest?

    // Look up only this trial's committed text. Do not persist a second copy
    // or show an unrelated recording that happened to finish more recently.
    var trialTranscript: String? {
        guard let test = recordingTest, let id = test.recordingID,
              test.stage == .savedNote || test.stage == .savedTask,
              let item = store.records.first(where: { $0.id == id && $0.origin == .watchVoice }) else { return nil }
        return item.originalTranscript ?? item.originalTaskInput ?? item.quickMemoText ?? item.text
    }

    func beginRecordingTest() {
        checkLink()
        recordingTest = RecordingTest(start: Date())
        publishFeedback(force: true)
    }

    func endRecordingTest() {
        guard recordingTest != nil else { return }
        recordingTest = nil
        publishFeedback(force: true)
    }

    private func observe(_ entry: WatchVoiceRecording, _ stage: RecordingTest.Stage) {
        guard var test = recordingTest else { return }
        test.observe(entry, stage)
        if test != recordingTest { recordingTest = test }
    }

    private var reviewChanges: AnyCancellable?
    private var reviewRevision: UInt64?
    private var reviewDate = Date.distantPast
    private var todayVoice: [Capture] = []

    private func refreshReview(at now: Date) {
        guard reviewRevision != store.recordsRevision || !Calendar.current.isDate(reviewDate, inSameDayAs: now) else { return }
        let start = Calendar.current.startOfDay(for: now)
        todayVoice = store.records.filter {
            $0.origin == .watchVoice && $0.archivedTaskStatus == nil && $0.createdAt >= start && $0.createdAt <= now
        }.sorted { $0.createdAt > $1.createdAt }
        reviewRevision = store.recordsRevision
        reviewDate = now
    }

    func review(_ request: WatchReviewRequest, at now: Date = Date()) -> WatchReviewPage {
        refreshReview(at: now)
        var page = WatchReviewPage(date: now, count: todayVoice.count)
        func content(_ item: Capture) -> String {
            if item.kind == .task { return item.originalTaskInput ?? item.text }
            return item.unifiedNoteText
        }
        if let id = request.id {
            guard let item = todayVoice.first(where: { $0.id == id }) else { return page }
            let remainder = content(item).dropFirst(request.offset)
            let part = String(remainder.prefix(4000))
            page.rows = [.init(id: id, date: item.createdAt, task: item.kind == .task, text: part)]
            if remainder.count > part.count { page.next = request.offset + part.count }
        } else {
            page.rows = todayVoice.prefix(12).map {
                .init(id: $0.id, date: $0.createdAt, task: $0.kind == .task, text: String(content($0).prefix(90)))
            }
        }
        return page
    }

    private let store: CaptureStore
    private let sync: CaptureFolderSync
    nonisolated private let spool = WatchVoiceSpool.local
    private let connection = WCSession.default
    private var job: Task<Bool, Never>?
    private var refreshRequested = false
    private var backgroundTime: UIBackgroundTaskIdentifier = .invalid

    private func finishBackgroundTime() {
        guard backgroundTime != .invalid else { return }
        let identifier = backgroundTime
        backgroundTime = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
    }

    init(store: CaptureStore, sync: CaptureFolderSync) {
        self.store = store
        self.sync = sync
        super.init()
        dayLive.send = { [weak self] in self?.requestDay($0) }
        if let data = UserDefaults.standard.data(forKey: retryKey),
           let prior = try? JSONDecoder().decode([UUID: Retry].self, from: data) {
            // A legacy "empty" retry could also have been a timeout or a missing
            // speech model. Recheck the audio once under the stricter policy.
            retries = prior.filter { $0.value.reason != "empty" }
        }
        dayReceipts = (UserDefaults.standard.stringArray(forKey: dayKey) ?? []).compactMap(UUID.init(uuidString:))
        dayProcessed = Set(dayReceipts)
        discardedIDs = (UserDefaults.standard.stringArray(forKey: discardedKey) ?? []).compactMap(UUID.init(uuidString:))
        discarded = Set(discardedIDs)
        noSpeech = Set((UserDefaults.standard.stringArray(forKey: noSpeechKey) ?? [])
            .compactMap(UUID.init(uuidString:))).intersection(discarded)
        if let ids = UserDefaults.standard.stringArray(forKey: receiptsKey) {
            receiptIDs = ids.compactMap(UUID.init(uuidString:))
        } else {
            // Earlier versions removed the phone audio without keeping a receipt
            // ledger. Offer recent memo IDs once, never their text or filenames.
            receiptIDs = store.records.lazy.filter { $0.quickMemoText?.isEmpty == false }.prefix(64).map(\.id)
            saveReceiptIDs()
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.processingIdentifier, using: .main) { [weak self] task in
            Task { @MainActor in
                guard let self else { task.setTaskCompleted(success: false); return }
                await self.handleBackgroundTask(task)
            }
        }
        if WCSession.isSupported() {
            reviewChanges = store.$records.dropFirst().debounce(for: .milliseconds(600), scheduler: RunLoop.main)
                .sink { [weak self] _ in self?.publishFeedback() }
            connection.delegate = self
            connection.activate()
        }
    }

    private struct Retry: Codable {
        let reason: String
        let after: Date
    }
    // A late file or a second WCSession channel must not restore a deleted
    // recording. Like saved receipts, keep only a bounded list of opaque IDs.
    private let discardedKey = "watchVoice.discarded.v1"
    private let noSpeechKey = "watchVoice.noSpeech.v1"
    private var noSpeech = Set<UUID>()
    private var discardedIDs: [UUID] = []
    private var discarded = Set<UUID>()
    private let dayKey = "watchVoice.ambient.receipts.v1"
    private let uploadKey = "watchVoice.ambient.sent.v1"
    private var uploaded = Set(UserDefaults.standard.stringArray(forKey: "watchVoice.ambient.sent.v1") ?? [])
    private var recentFinals = [UUID: String]()
    private var dayReceipts = [UUID]()
    private var dayProcessed = Set<UUID>()
    private func isSaved(_ id: UUID) -> Bool { store.hasProcessed(id) || dayProcessed.contains(id) }
    private func isFinished(_ id: UUID) -> Bool { isSaved(id) || discarded.contains(id) }

    private func saveDay(_ entry: WatchVoiceRecording, text: String, scope: String?) throws {
        let lines = DayRecordingDigest.entries(text, at: entry.startedAt)
        if !lines.isEmpty {
            guard let scope, scope == sync.diaryScope else { throw TranscriptionError.diary }
            for line in lines where sync.browseCatalog?.diaryReceipts?.contains(line.id) != true {
                do { try sync.appendDiary(line) } catch { throw TranscriptionError.diary }
            }
            sync.syncNow()
        }
        // Do not retain raw text or create a Capture. Save only after every
        // useful excerpt has been committed to the durable phone queue.
        dayReceipts.insert(entry.id, at: 0)
        dayProcessed.insert(entry.id)
        if dayReceipts.count > 4096 { dayProcessed.remove(dayReceipts.removeLast()) }
        UserDefaults.standard.set(dayReceipts.map(\.uuidString), forKey: dayKey)
    }

    private func rememberDiscard(_ id: UUID, empty: Bool = false) {
        guard !isFinished(id) else { return }
        discardedIDs.insert(id, at: 0)
        discarded.insert(id)
        if empty { noSpeech.insert(id) }
        if discardedIDs.count > 2048 {
            let expired = discardedIDs.removeLast()
            discarded.remove(expired)
            noSpeech.remove(expired)
        }
        UserDefaults.standard.set(noSpeech.map(\.uuidString), forKey: noSpeechKey)
        UserDefaults.standard.set(discardedIDs.map(\.uuidString), forKey: discardedKey)
    }

    private var retryWake: Task<Void, Never>?
    private let retryKey = "watchVoice.retries.v1"
    private let receiptsKey = "watchVoice.receipts.v1"
    private var retries: [UUID: Retry] = [:]
    private var receiptIDs: [UUID] = []
    private var lastFeedback: WatchVoiceFeedback?
    private var queriedIDs: [UUID] = []

    private var lastReport = ""

    // Aggregate diagnostics only. Never log audio, transcripts or recording identifiers.
    private func report(_ stage: String) {
        let state = "refresh=\(UIApplication.shared.backgroundRefreshStatus.rawValue) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled) active=\(connection.activationState.rawValue) watch=\(connection.isWatchAppInstalled) app=\(UIApplication.shared.applicationState.rawValue) pending=\(pendingCount) retry=\(retries.count) stage=\(stage)"
        guard lastReport != state else { return }
        try? state.write(to: URL.cachesDirectory.appendingPathComponent("voice-state.txt"), atomically: true, encoding: .utf8)
        lastReport = state
    }

    func issueLabel(for id: UUID) -> String {
        if id == activeID { return "转写中" }
        guard let retry = retries[id] else { return "等待转写" }
        switch TranscriptionError(rawValue: retry.reason) {
        case .empty: return "未识别到文字"
        case .timeout: return "转写超时"
        case .unavailable: return "中文听写暂不可用"
        case .requiresUpdate: return "需更新 iOS"
        case .save: return "保存失败"
        case .connection: return "等待手表确认"
        case .diary: return "请检查日记同步文件夹后重试"
        case nil: return "转写未完成"
        }
    }

    func audioURL(for id: UUID) -> URL { spool.audio(for: id) }

    func retry(_ id: UUID) {
        guard job == nil, pendingItems.contains(where: { $0.id == id }) else { return }
        retries[id] = nil
        start(only: id)
    }

    func retryPending() {
        guard job == nil else { return }
        retries.removeAll()
        start()
    }

    func resumePending() { start() }

    #if PHONE_INBOX_SNAPSHOTS
    func loadFixtureRecordings() { refreshItems() }
    #endif

    @discardableResult
    func discard(_ id: UUID) -> Bool {
        guard activeID != id, let recording = pendingItems.first(where: { $0.id == id }),
              !isFinished(id) else { return false }
        rememberDiscard(id)
        dayLive.complete(recording, text: "")
        observe(recording, .cancelled)
        finish(recording)
        refreshItems()
        publishFeedback()
        if job == nil {
            retryWake?.cancel()
            scheduleRetry()
            if pendingItems.isEmpty { status = Self.idle }
        }
        return true
    }

    private func refreshItems() {
        let items = Array(spool.pending().reversed())
        let ids = Set(items.map(\.id))
        retries = retries.filter { ids.contains($0.key) }
        workItems = items
        pendingItems = items.filter { !isFinished($0.id) }
        if let data = try? JSONEncoder().encode(retries), data != UserDefaults.standard.data(forKey: retryKey) {
            UserDefaults.standard.set(data, forKey: retryKey)
        }
    }

    private func start(only id: UUID? = nil) {
        guard job == nil else { refreshRequested = true; return }
        retryWake?.cancel()
        retryWake = nil
        refreshItems()
        publishFeedback()
        guard !workItems.isEmpty else {
            status = Self.idle
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.processingIdentifier)
            report("idle")
            return
        }
        guard workItems.contains(where: shouldAttempt) else {
            scheduleRetry()
            status = pendingItems.isEmpty ? Self.idle : "原录音已保留"
            report("retained")
            return
        }
        // Preserve a system retry if iOS suspends us mid-analysis.
        scheduleBackgroundRetry()
        backgroundTime = UIApplication.shared.beginBackgroundTask(withName: "Transcribe Watch recording") { [weak self] in
            self?.job?.cancel()
            self?.finishBackgroundTime()
        }
        isProcessing = true
        job = Task {
            defer {
                self.job = nil
                isProcessing = false
                finishBackgroundTime()
            }
            var target = id
            var attempted = Set<UUID>()
            var wroteText = false
            repeat {
                refreshRequested = false
                refreshItems()
                let batch = workItems.filter { entry in
                    (target == nil || target == entry.id) && !attempted.contains(entry.id) && shouldAttempt(entry)
                }
                let ready = batch.filter { isFinished($0.id) }
                let fresh = batch.filter { !isFinished($0.id) && retries[$0.id] == nil }
                let backlog = batch.filter { !isFinished($0.id) && retries[$0.id] != nil }
                let ordered = fresh + backlog
                for entry in ready + ordered.filter({ !$0.isAmbient }) + ordered.filter({ $0.isAmbient }) {
                    if Task.isCancelled { break }
                    // A queued row may have been removed while another transcription awaited.
                    guard workItems.contains(where: { $0.id == entry.id }) else { continue }
                    attempted.insert(entry.id)
                    let wasSaved = store.hasProcessed(entry.id)
                    let notify = !entry.isAmbient && !isFinished(entry.id) && retries[entry.id] == nil
                    await process(entry, notify: notify)
                    let saved = store.hasProcessed(entry.id)
                    if !wasSaved && saved { wroteText = true }
                    if notify && !Task.isCancelled && !discarded.contains(entry.id) {
                        lastOutcome = Outcome(saved: saved, isTask: saved && savedAsTask(entry.id))
                    }
                    if refreshRequested { break }
                }
                target = nil
            } while refreshRequested && !Task.isCancelled
            // Background commits already own a flush lease in SuishouPhoneApp.
            // Do not hold the recorder queue open while iCloud is unavailable.
            if wroteText { sync.syncNow() }
            refreshItems()
            publishFeedback()
            status = pendingItems.isEmpty ? Self.idle : "原录音已保留"
            report(workItems.isEmpty ? "idle" : "retained")
            scheduleRetry()
            return workItems.isEmpty
        }
    }

    private func shouldAttempt(_ entry: WatchVoiceRecording) -> Bool {
        guard let retry = retries[entry.id] else { return true }
        if isFinished(entry.id) && retry.reason != "cleanup" { return true }
        return retry.after <= Date()
    }

    // Persist the decision before notifying the watch. Failure to remove a
    // local file only retries cleanup, never recognition or record creation.
    private func finish(_ recording: WatchVoiceRecording) {
        let id = recording.id
        guard isFinished(id) else { return }
        if recording.isAmbient {
            dayLive.forget(id)
            recentFinals[id] = nil
            if uploaded.remove(id.uuidString) != nil {
                UserDefaults.standard.set(Array(uploaded), forKey: uploadKey)
            }
        }
        acknowledge(recording)
        do {
            try spool.remove(id)
            retries[id] = nil
        } catch {
            retries[id] = Retry(reason: "cleanup", after: Date().addingTimeInterval(60))
        }
    }

    // Never replay a paid upload during a diary write retry or a background
    // expiration. Only IDs survive a restart; the original still has local ASR.
    private func preciseText(_ recording: WatchVoiceRecording, config: CaptureModelConfig) async throws -> String? {
        let id = recording.id
        guard recording.isAmbient,
              CaptureModelPreferences.daySpeechConfig(startedAt: recording.startedAt) == config else { return nil }
        if let text = recentFinals[id] { return text }
        guard !uploaded.contains(id.uuidString) else { return nil }
        let pcm = try await PhoneLiveSpeech.dayPCM(spool.audio(for: id))
        try Task.checkCancellation()
        guard !pcm.isEmpty, CaptureModelPreferences.daySpeechConfig(startedAt: recording.startedAt) == config else { return nil }
        uploaded.insert(id.uuidString)
        UserDefaults.standard.set(Array(uploaded), forKey: uploadKey)
        let text = try await CaptureModelService.transcribeSegment(config, pcm16: pcm, startedAt: recording.startedAt)
        if recentFinals.count >= 32, let first = recentFinals.keys.first { recentFinals[first] = nil }
        recentFinals[id] = text
        return text
    }

    private func process(_ recording: WatchVoiceRecording, notify: Bool) async {
        let id = recording.id
        defer {
            activeID = nil
            refreshItems()
            publishFeedback()
        }
        do {
            try Task.checkCancellation()
            if !isFinished(id) {
                activeID = id
                observe(recording, .transcribing)
                status = "正在转写手表录音"
                publishFeedback()
                report("transcribing")
                #if NEVEN_PHONE
                let progress = notify ? PhoneLiveSession(.watch) : nil
                progress?.beginWork("正在转写手表录音")
                defer {
                    let saved = store.hasProcessed(id)
                    if discarded.contains(id) { progress?.cancel() }
                    else { progress?.finish(saved ? (savedAsTask(id) ? "已存入任务" : "已存入笔记") : "转写待重试", failed: !saved) }
                }
                #endif
                let scope = sync.diaryScope
                let precision = recording.isAmbient ? CaptureModelPreferences.daySpeechConfig(startedAt: recording.startedAt) : nil
                if let precision {
                    let result = try? await preciseText(recording, config: precision)
                    try Task.checkCancellation()
                    if let result, CaptureModelPreferences.daySpeechConfig(startedAt: recording.startedAt) == precision {
                        // The sealed file has more context than a live revision.
                        // Never splice a partial preview back into a complete result.
                        dayLive.complete(recording, text: result, source: .precision)
                        try saveDay(recording, text: result, scope: scope)
                        finish(recording)
                        return
                    }
                }
                let text: String
                do {
                    text = try await Self.transcribe(spool.audio(for: id))
                } catch TranscriptionError.empty {
                    try Task.checkCancellation()
                    let recovered = recording.isAmbient ? dayLive.revised(id, original: "") : ""
                    guard !recovered.isEmpty else {
                        observe(recording, .empty)
                        dayLive.complete(recording, text: "")
                        rememberDiscard(id, empty: true)
                        finish(recording)
                        return
                    }
                    text = recovered
                }
                try Task.checkCancellation()
                if recording.isAmbient {
                    let final = dayLive.revised(id, original: text)
                    dayLive.complete(recording, text: final, source: precision != nil ? .fallback : (final == text ? .local : .corrected))
                    try saveDay(recording, text: final, scope: scope)
                    finish(recording)
                    return
                }
                if !store.hasProcessed(id) {
                    let task = CaptureClassifier.watchTaskTitle(in: text, capturedAt: recording.startedAt)
                    let lines = text.split(separator: "\n", maxSplits: 1)
                    guard let first = lines.first else { throw TranscriptionError.empty }
                    let body = task == nil && lines.count == 2 ? String(lines[1]) : ""
                    // One atomic write with the original transcript and recording ID.
                    // An offline take's "tomorrow" refers to when it was recorded.
                    guard store.add(text, id: id, capturedAt: recording.startedAt,
                                    kindOverride: task == nil ? .thought : .task,
                                    formattedBody: (task ?? String(first), body),
                                    quickMemoText: task == nil ? text : nil,
                                    origin: .watchVoice) != nil else { throw TranscriptionError.save }
                }
            }
            if store.hasProcessed(id) {
                observe(recording, savedAsTask(id) ? .savedTask : .savedNote)
            }
            finish(recording)
        } catch is CancellationError where Task.isCancelled {
            observe(recording, .retry)
            report("interrupted")
        } catch {
            observe(recording, .retry)
            let reason = (error as? TranscriptionError)?.rawValue ?? "retry"
            retries[id] = Retry(reason: reason, after: Date().addingTimeInterval(60))
            report("retry-" + reason)
        }
    }

    private func saveReceiptIDs() {
        UserDefaults.standard.set(receiptIDs.map(\.uuidString), forKey: receiptsKey)
    }

    private func savedAsTask(_ id: UUID) -> Bool {
        store.records.first { $0.id == id }?.kind == .task
    }

    // Keep confirmations beyond the lifetime of the phone's audio. The watch
    // can request them again even after both apps restart or either is offline.
    private func acknowledge(_ recording: WatchVoiceRecording) {
        let saved = isSaved(recording.id)
        guard saved || discarded.contains(recording.id) else { return }
        if saved && !receiptIDs.contains(recording.id) {
            receiptIDs.insert(recording.id, at: 0)
            receiptIDs = Array(receiptIDs.prefix(128))
            saveReceiptIDs()
        }
        guard connection.activationState == .activated else { return }
        let receipt = saved ? recording.receipt(isTask: savedAsTask(recording.id))
                            : (noSpeech.contains(recording.id) ? recording.emptyReceipt : recording.discardReceipt)
        if !connection.outstandingUserInfoTransfers.contains(where: {
            (WatchVoiceRecording.savedID($0.userInfo) ?? WatchVoiceRecording.discardedID($0.userInfo)) == recording.id
        }) { connection.transferUserInfo(receipt) }
        if connection.isReachable {
            connection.sendMessage(receipt, replyHandler: nil, errorHandler: nil)
        }
    }

    private func publishFeedback(force: Bool = false) {
        guard connection.activationState == .activated else { return }
        var seen = Set<UUID>()
        let saved = (queriedIDs + receiptIDs).filter { seen.insert($0).inserted && isSaved($0) }
        seen.removeAll(keepingCapacity: true)
        let removed = (queriedIDs + discardedIDs.prefix(128)).filter {
            seen.insert($0).inserted && discarded.contains($0) && !isSaved($0)
        }
        let pending = pendingItems.map(\.id)
        let attention = pending.filter { retries[$0] != nil && $0 != activeID }
        let now = Date()
        refreshReview(at: now)
        if !force, let old = lastFeedback, old.todayCount == todayVoice.count,
           Calendar.current.isDate(old.updatedAt, inSameDayAs: now), old.saved == saved, old.pending == pending,
           (old.discarded ?? []) == removed, old.needsAttention == attention, old.transcribing == activeID { return }
        let tasks: Set<UUID>
        if let old = lastFeedback, old.saved == saved {
            tasks = old.savedTasks ?? []
        } else {
            let ids = Set(saved)
            tasks = Set(store.records.lazy.filter { $0.kind == .task && ids.contains($0.id) }.map(\.id))
        }
        var feedback = WatchVoiceFeedback(saved: saved, savedTasks: tasks, pending: pending,
                                          needsAttention: attention, transcribing: activeID, discarded: removed,
                                          noSpeech: noSpeech, testUntil: recordingTest?.until)
        feedback.todayCount = todayVoice.count
        var payload = feedback.metadata
        guard !payload.isEmpty else { return }
        if let subscription, subscription.expires > Date() {
            payload.merge(subscription.metadata) { _, new in new }
        }
        if let ticket = dayLive.pendingControl?.invitation, invited == ticket.id, ticket.expires > Date() {
            payload.merge(ticket.metadata) { _, new in new }
        }
        do {
            try connection.updateApplicationContext(payload)
            lastFeedback = feedback
        } catch { lastFeedback = nil }
        if connection.isReachable {
            connection.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
    }

    private func reconcileWatch() {
        checkLink()
        guard connection.activationState == .activated else { return }
        if let state = WatchDayState.decode(connection.receivedApplicationContext) { dayLive.receive(state) }
        dayLive.link(connection.isReachable)
        queriedIDs = WatchVoiceQuery(metadata: connection.receivedApplicationContext)?.ids ?? []
        refreshItems()
        publishFeedback(force: true)
    }

    private func scheduleRetry() {
        let pending = workItems
        guard !pending.isEmpty else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.processingIdentifier)
            return
        }
        scheduleBackgroundRetry()
        guard UIApplication.shared.applicationState == .active,
              let next = pending.compactMap({ retries[$0.id]?.after }).min() else { return }
        let wait = max(1, next.timeIntervalSinceNow)
        retryWake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            guard UIApplication.shared.applicationState == .active else { return }
            self?.resumePending()
        }
    }

    private func scheduleBackgroundRetry() {
        let request = BGProcessingTaskRequest(identifier: Self.processingIdentifier)
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private func handleBackgroundTask(_ task: BGTask) async {
        resumePending()
        let pendingJob = job
        task.expirationHandler = { pendingJob?.cancel() }
        let succeeded = await pendingJob?.value ?? true
        task.setTaskCompleted(success: succeeded)
    }

    enum TranscriptionError: String, LocalizedError {
        case requiresUpdate, unavailable, empty, timeout, save, connection, diary

        var errorDescription: String? {
            switch self {
            case .requiresUpdate: "请更新到 iOS 26 或以上以转写，录音已保留"
            case .unavailable: "中文听写暂不可用，录音已保留"
            case .empty: "未识别到文字，未保存"
            case .timeout: "转写超时，录音已保留，稍后重试"
            case .save: "文字保存失败，录音已保留"
            case .connection: "文字已保存，等待通知手表"
            case .diary: "日记未保存，录音已保留，请检查同步设置"
            }
        }
    }

    static func transcribePhoneRecording(_ url: URL) async throws -> String {
        try await transcribe(url)
    }

    private static func transcribe(_ url: URL) async throws -> String {
        guard #available(iOS 26.0, *) else { throw TranscriptionError.requiresUpdate }
        let file = try AVAudioFile(forReading: url)
        guard file.length >= 0 else { throw CocoaError(.fileReadCorruptFile) }
        guard file.length > 0 else { throw TranscriptionError.empty }
        let seconds = Double(file.length) / max(1, file.fileFormat.sampleRate)
        let mandarin = Locale(identifier: "zh-CN")
        return try await recognize(primaryLimit: max(14, seconds * 1.5), fallbackLimit: max(12, seconds), primary: {
            guard SpeechTranscriber.isAvailable,
                  let locale = await SpeechTranscriber.supportedLocale(equivalentTo: mandarin) else {
                throw TranscriptionError.unavailable
            }
            let module = SpeechTranscriber(locale: locale, preset: .transcription)
            return try await transcribe(url, using: module, results: module.results) { String($0.text.characters) }
        }, fallback: {
            guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: mandarin) else {
                throw TranscriptionError.unavailable
            }
            let module = DictationTranscriber(locale: locale, preset: .longDictation)
            return try await transcribe(url, using: module, results: module.results) { String($0.text.characters) }
        })
    }

    // Each engine gets its own deadline. A timed-out worker can only return
    // text to its closed stream, never save a second note or remove the file.
    private static func recognize(
        primaryLimit: Double, fallbackLimit: Double,
        primary: @escaping @MainActor () async throws -> String,
        fallback: @escaping @MainActor () async throws -> String
    ) async throws -> String {
        do {
            return try await attempt(limit: primaryLimit, operation: primary)
        } catch {
            try Task.checkCancellation()
            let primaryError = error
            do {
                return try await attempt(limit: fallbackLimit, operation: fallback)
            } catch {
                try Task.checkCancellation()
                // A timeout followed by silence is inconclusive. Do not delete
                // unless both recognizers completed without any words.
                if case TranscriptionError.empty = error { throw primaryError }
                if case TranscriptionError.unavailable = error,
                   primaryError as? TranscriptionError != .empty { throw primaryError }
                throw error
            }
        }
    }

    private static func attempt(
        limit: Double, operation: @escaping @MainActor () async throws -> String
    ) async throws -> String {
        try Task.checkCancellation()
        let (stream, result) = AsyncThrowingStream<String, Error>.makeStream()
        let worker = Task {
            do {
                try Task.checkCancellation()
                let text = try await operation().trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.contains(where: { $0.isLetter || $0.isNumber }) else { throw TranscriptionError.empty }
                result.yield(text)
                result.finish()
            } catch {
                result.finish(throwing: error)
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(limit)) } catch { return }
            result.finish(throwing: TranscriptionError.timeout)
        }
        defer { timeout.cancel(); worker.cancel() }
        for try await text in stream {
            try Task.checkCancellation()
            return text
        }
        throw CancellationError()
    }

    @available(iOS 26.0, *)
    private static func transcribe<Results: AsyncSequence & Sendable>(
        _ url: URL, using module: any SpeechModule, results: Results,
        text: @escaping @Sendable (Results.Element) -> String
    ) async throws -> String where Results.Element: SpeechModuleResult & Sendable {
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await installation.downloadAndInstall()
        }
        try Task.checkCancellation()
        let file = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [module])
        let transcript = Task {
            var output = ""
            for try await result in results where result.isFinal {
                try Task.checkCancellation()
                output += text(result)
            }
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        defer { transcript.cancel() }
        let output = try await withTaskCancellationHandler {
            do {
                guard let end = try await analyzer.analyzeSequence(from: file) else { throw TranscriptionError.empty }
                try await analyzer.finalizeAndFinish(through: end)
                return try await transcript.value
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            transcript.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
        guard !output.isEmpty else { throw TranscriptionError.empty }
        return output
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor [weak self] in
            self?.reconcileWatch()
            self?.resumePending()
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.reconcileWatch() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            self?.checkLink()
            self?.dayLive.link(session.isReachable)
            if session.isReachable {
                self?.reconcileWatch()
                self?.resumeDueRecordings()
            }
        }
    }

    private func resumeDueRecordings() {
        if job == nil, workItems.contains(where: shouldAttempt) { resumePending() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        if let state = WatchDayState.decode(applicationContext) {
            Task { @MainActor [weak self] in self?.dayLive.receive(state) }
        }
        guard let query = WatchVoiceQuery(metadata: applicationContext) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            queriedIDs = query.ids
            refreshItems()
            publishFeedback(force: true)
            resumeDueRecordings()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        self.session(session, didReceiveMessage: userInfo)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if let state = WatchDayState.decode(message) {
            Task { @MainActor [weak self] in self?.dayLive.receive(state) }
            return
        }
        if let signal = WatchVoiceSignal.decode(message) {
            Task { @MainActor [weak self] in
                let stage: RecordingTest.Stage = switch signal.phase {
                case .began: .recording
                case .ended: .transferring
                case .cancelled: .cancelled
                case .denied: .denied
                case .failed: .failed
                case .empty: .empty
                }
                self?.observe(signal.recording, stage)
            }
            return
        }
        guard let entry = WatchVoiceRecording(metadata: message) else { return }
        let audio = message["audio"] as? Data
        Task { @MainActor [weak self] in
            guard let self else { return }
            if isFinished(entry.id) {
                acknowledge(entry)
                publishFeedback()
            } else if let audio, !audio.isEmpty, audio.count <= 60 * 1024 {
                do {
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    try audio.write(to: tmp, options: .atomic)
                    try spool.receive(entry, from: tmp)
                } catch { status = "等待接收完整录音" }
            }
            resumePending()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        if let invitation = WatchDayInvitation.decode(message) {
            Task { @MainActor [weak self] in
                replyHandler(self?.controlReply(for: invitation.session, ticket: invitation) ?? [:])
            }
            return
        }
        if let request = WatchReviewRequest.decode(message) {
            Task { @MainActor [weak self] in replyHandler(self?.review(request).metadata ?? [:]) }
            return
        }
        guard let packet = WatchDayPacket.decode(message) else { replyHandler(["watching": false]); return }
        Task { @MainActor [weak self] in
            var reply = self?.controlReply(for: packet.session) ?? [:]
            reply["watching"] = self?.dayLive.accept(packet) == true
            replyHandler(reply)
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let recording = WatchVoiceRecording(metadata: file.metadata) else { return }
        do {
            // WatchConnectivity removes its temporary URL when this method returns.
            try spool.receive(recording, from: file.fileURL)
            let report = recording.isAmbient ? file.metadata.flatMap(WatchDayState.decode) : nil
            Task { @MainActor [weak self] in
                if let report { self?.dayLive.receive(report) }
                self?.resumePending()
            }
        } catch {
            Task { @MainActor [weak self] in self?.status = "接收失败，原录音仍在手表" }
        }
    }
}
